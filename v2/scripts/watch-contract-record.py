#!/usr/bin/env python3
"""Record real plugin handlers through TestClient, never a listening server.

Use the isolated Python/core environment documented in native/watch/WatchTests/Fixtures/README.md.
Only inputs, identities, producer timing and dependencies are controlled; responses are
captured verbatim. --check compares bytes and exits nonzero on any producer drift.
"""
import argparse
import base64
import hashlib
import itertools
import json
import os
import signal
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--plugin", required=True, type=Path)
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parents[1] / "native/watch/WatchTests/Fixtures/WatchContract.json")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--legacy-plugin", action="store_true", help="Record older plugins that raise SSE saturation after headers and lack cut-description safety")
    args = parser.parse_args()
    def deadline(*_):
        raise TimeoutError("Contract recording exceeded its 120-second real-time budget")
    signal.signal(signal.SIGALRM, deadline)
    signal.alarm(120)
    root = args.plugin.resolve()
    plugin = root / "hermes-hq-push"
    sys.path.insert(0, str(plugin))
    # Fail closed against an accidental transport change in this tooling or its dependencies.
    def no_network(event, _):
        if event in {"socket.bind", "socket.connect", "socket.getaddrinfo"}:
            raise RuntimeError("Contract recorder forbids listening/network access: " + event)
    sys.addaudithook(no_network)
    import pytest
    import test_watch_api as api
    import test_watch_asks as asks
    import test_watch_asks_cards as cards
    import test_watch_bot_param as bot_tests
    from gateway.session_authority import SessionAuthority
    from types import SimpleNamespace

    class Patch(pytest.MonkeyPatch):
        def __enter__(self):
            return self

        def __exit__(self, *_):
            self.undo()

    counter = itertools.count(1)
    samples = {}
    producer_failures = {}
    with pytest.MonkeyPatch.context() as fixed, tempfile.TemporaryDirectory(prefix="watch-contract-") as temporary:
        fixed.setattr(uuid, "uuid4", lambda: uuid.UUID(int=next(counter) << 80))
        fixed.setattr(time, "time", lambda: 1_800_000_000.0)
        # No wall-clock-dependent SSE lifetime or heartbeat count. Keep the actual route,
        # generator, replay, projection and Bridge queue; trigger one wake deterministically.
        def rig(name, running=False):
            patch = Patch()
            watch = api._load("contract_" + name)
            patch.setattr(watch, "_require_plugin_consent", lambda profile: None)
            authority = asks.AskAuthority()
            metadata = {}
            def replace(key, before, after):
                if metadata.get(key) != before:
                    return False
                metadata[key] = after
                return True
            authority.persistence.state_meta = SimpleNamespace(get=metadata.get, set=metadata.__setitem__, replace=replace)
            live = authority.add("s1", running=running)
            client, holder = asks._client(watch, patch, authority)
            return patch, watch, authority, live, client, holder

        def save(name, response, **evidence):
            headers = {key: value for key, value in response.headers.items() if key.lower() in {
                "content-type", "cache-control", "etag", "x-accel-buffering", "x-content-type-options", "retry-after"}}
            binary = not headers.get("content-type", "").startswith(("application/json", "text/")) and bool(response.content)
            sample = {"method": response.request.method,
                      "route": response.request.url.raw_path.decode(),
                      "status": response.status_code, "headers": headers,
                      "request_headers": {key: value for key, value in response.request.headers.items()
                          if key.lower() in {"accept", "content-type", "last-event-id", "if-none-match"}},
                      "request_body": response.request.content.decode(),
                      "body": base64.b64encode(response.content).decode() if binary else response.text}
            if binary:
                sample["encoding"] = "base64"
            if evidence:
                sample["evidence"] = evidence
            assert name not in samples
            samples[name] = sample
            return response

        def get(client, route, **kwargs):
            return client.get(api.PREFIX + route, headers=api.ALICE, **kwargs)

        patch, watch, authority, live, client, holder = rig("main")
        with patch, client:
            capabilities = save("capabilities_on", get(client, "/capabilities?bot=default"))
            queue_only = tuple(map(int, capabilities.json()["plugin"].split("."))) >= (0, 9, 119)
            if not args.legacy_plugin:
                assert not {"bots", "avatars"}.intersection(capabilities.json()["features"])
                assert not any("/bots" in route.path for route in watch.router.routes)
            if queue_only:
                assert capabilities.json()["features"]["steer"] is False
            save("state_empty", get(client, "/sessions/s1/state?bot=default"))
            save("state_idle", get(client, "/sessions/s1/state?bot=default"))
            authority.state["s1"] = (3, "running")
            live.event_stream.execution = {"execution_generation": 3, "admission_id": "adm-1"}
            live.event_stream.note_progress(3, "tool.start", {"tool_id": "tool-1", "name": "terminal"})
            save("state_running", get(client, "/sessions/s1/state?bot=default"))
            save("asks_empty_running", asks._list(client))
            question = asks.ask_question(authority, "s1", question="Which trail?", choices=("Loop", "Ridge"))
            save("state_waiting", get(client, "/sessions/s1/state?bot=default"))
            save("question_single", asks._list(client))
            save("question_answer", asks._answer(client, question.clarify_id, {"answer": "Ridge"}), expected_waiter="Ridge")
            assert question.event.is_set() and question.response == "Ridge"
            save("question_replayed", asks._answer(client, question.clarify_id, {"answer": "Ridge"}))
            save("question_already_answered", asks._answer(client, question.clarify_id, {"answer": "Loop"}))
            save("asks_settled", asks._list(client))
            entry = asks.ask_question(authority, "s1", question="Which days?", choices=("Friday", "Saturday", "Sunday"), multi_select=True)
            save("question_multi", asks._list(client))
            save("multi_answer", asks._answer(client, entry.clarify_id, {"answer": '["Friday","Sunday"]'}), expected_waiter='["Friday","Sunday"]')
            assert entry.response == '["Friday","Sunday"]'
            entry = asks.ask_question(authority, "s1", question="What should we bring?", choices=())
            save("question_free_text", asks._list(client))
            save("free_text_answer", asks._answer(client, entry.clarify_id, {"answer": "Water and a map"}), expected_waiter="Water and a map")
            assert entry.response == "Water and a map"
            for name, choice in (("approve", "once"), ("deny", "deny")):
                entry = asks.ask_approval(authority, "s1", command="echo trail", description="Print a trail label")
                save("approval_" + name, asks._list(client))
                save("approval_" + name + "_answer", asks._answer(client, entry.data["request_id"], {"choice": choice}), expected_waiter=choice)
                assert entry.event.is_set() and entry.result == choice
            entry = asks.ask_approval(authority, "s1", command="echo " + "x" * watch.ASK_COMMAND_MAX, description="Print a long sample")
            save("approval_cut", asks._list(client))
            save("error_422", asks._answer(client, entry.data["request_id"], {"choice": "once"}))
            save("approval_cut_deny", asks._answer(client, entry.data["request_id"], {"choice": "deny"}))
            assert entry.result == "deny"
            entry = asks.ask_approval(authority, "s1", command="echo trail", description="Print " + "x" * 1000)
            description = save("approval_description_cut", asks._list(client))
            if not args.legacy_plugin:
                approval = description.json()["asks"][0]
                assert approval["whole_command"] is False and approval["choices"] == ["deny"]
                refused = save("approval_description_refused", asks._answer(client, entry.data["request_id"], {"choice": "once"}))
                assert refused.status_code == 422 and not entry.event.is_set()
            save("approval_description_deny", asks._answer(client, entry.data["request_id"], {"choice": "deny"}))
            assert entry.result == "deny"
            entry = asks.ask_approval(authority, "s1", command="write notes.md", description="Edit notes", edit={"diff": "+ sample"})
            edit = save("approval_edit", asks._list(client))
            if queue_only:
                view = edit.json()["asks"][0]
                assert view["whole_command"] is False and view["choices"] == ["deny"]
                refused = save("approval_edit_refused", asks._answer(client, entry.data["request_id"], {"choice": "once"}))
                assert refused.status_code == 422 and not entry.event.is_set()
            save("approval_edit_deny", asks._answer(client, entry.data["request_id"], {"choice": "deny"}))
            assert entry.result == "deny"
            if queue_only:
                entry = asks.ask_approval(authority, "s1", command="connectors__mail__SEND_MESSAGE", description="Send a trail reminder",
                    effect={"kind": "mail", "account": "sample-account", "recipients": ["sample-recipient"]})
                effect = save("approval_connector_effect", asks._list(client))
                view = effect.json()["asks"][0]
                assert view["whole_command"] is False and view["choices"] == ["deny"] and "effect" not in view
                assert "sample-recipient" not in effect.text
                refused = save("approval_connector_refused", asks._answer(client, entry.data["request_id"], {"choice": "once"}))
                assert refused.status_code == 422 and not entry.event.is_set()
                save("approval_connector_deny", asks._answer(client, entry.data["request_id"], {"choice": "deny"}))
                assert entry.result == "deny"
            entry = asks.ask_approval(authority, "s1", command="Save 2 scheduled jobs", description="Schedule sample jobs", kind="schedule", jobs=cards._jobs())
            save("approval_jobs", asks._list(client))
            save("jobs_refused", asks._answer(client, entry.data["request_id"], {"choice": "once"}))
            asks._answer(client, entry.data["request_id"], {"choice": "deny"})
            # Settle elsewhere through Hermes's real respond, not through this plugin's replay memo.
            from gateway.session_contract import SessionActor, SessionRef
            entry = asks.ask_approval(authority, "s1", command="echo trail", description="Print a label")
            save("approval_peer_before", asks._list(client))
            actor = SessionActor("alice", authority.profile_id, frozenset({"session:read", "session:approve"}), "peer")
            live.subscribers["peer"] = actor
            client.portal.call(SessionAuthority.respond, authority, actor, SessionRef(authority.profile_id, "s1"), 3,
                               entry.data["request_id"], {"choice": "deny"})
            save("approval_answered_elsewhere", asks._answer(client, entry.data["request_id"], {"choice": "once"}))
            assert entry.result == "deny"
            live.subscribers.clear()
            # A real open server request, one question at a time (the plugin's own Batch setup).
            batch = cards.Batch(live, "s1")
            for index, answer in enumerate(("The ridge path", '["Friday","Sunday"]', "Water and a map")):
                save(f"batch_{index + 1}", asks._list(client))
                save(f"batch_{index + 1}_answer", asks._answer(client, batch.request_id + f":q{index}", {"answer": answer}))
            assert batch.done() == {"answers": {"q0": "The ridge path", "q1": '["Friday","Sunday"]', "q2": "Water and a map"}, "outcome": "submitted"}
            save("batch_settled", asks._list(client))

            authority.state["s1"] = (3, "idle")
            body = {"client_id": "watch-contract-0001", "text": "Plan a walk", "mode": "queue", "origin": {"kind": "watch"}}
            route = api.PREFIX + "/sessions/s1/messages?bot=default"
            save("message_accepted", client.post(route, json=body, headers=api.ALICE))
            save("message_duplicate", client.post(route, json=body, headers=api.ALICE))
            assert len(authority.submits) == 1
            save("error_409", client.post(route, json={**body, "text": "Changed words"}, headers=api.ALICE))
            save("message_refused", client.post(route, json=body, headers=api.BOB))
            save("message_not_found", client.post(api.PREFIX + "/sessions/not-found/messages?bot=default", json=body, headers=api.ALICE))
            save("message_too_long", client.post(route, json={**body, "client_id": "watch-contract-0002", "text": "x" * 16001}, headers=api.ALICE))
            save("asks_idle", asks._list(client))
            authority.state["s1"] = (3, "running")
            expiring = asks.ask_question(authority, "s1", question="Which trail?", choices=("Loop", "Ridge"))
            save("question_expiring", asks._list(client))
            assert asks._clarify().wait_for_response(expiring.clarify_id, 0.001) is None
            assert expiring.event.is_set()
            save("question_expired", asks._answer(client, expiring.clarify_id, {"answer": "Ridge"}))
            peer_question = asks.ask_question(authority, "s1", question="Which trail?", choices=("Loop", "Ridge"))
            save("question_peer_before", asks._list(client))
            peer_actor = SessionActor("alice", authority.profile_id, frozenset({"session:read", "session:respond"}), "peer")
            live.subscribers["peer-question"] = peer_actor
            async def answer_elsewhere():
                return await SessionAuthority.respond(authority, peer_actor, SessionRef(authority.profile_id, "s1"), 3,
                    peer_question.clarify_id, {"answer": "Loop"}, kind="clarify")
            client.portal.call(answer_elsewhere)
            save("question_answered_elsewhere", asks._answer(client, peer_question.clarify_id, {"answer": "Ridge"}))
            assert peer_question.response == "Loop"
            live.subscribers.clear()
            submit = authority.submit
            async def slow_submit(actor, request):
                import asyncio
                await asyncio.sleep(0.02)
                return await submit(actor, request)
            with pytest.MonkeyPatch.context() as slow:
                slow.setattr(authority, "submit", slow_submit)
                slow.setattr(watch, "SEND_TIMEOUT", 0.001)
                save("message_timeout", client.post(route, json={**body, "client_id": "watch-contract-slow"}, headers=api.ALICE))
                client.portal.call(__import__("asyncio").sleep, 0.03)
                assert len(authority.submits) == 2  # shielded admission still completed
            save("error_401", client.get(api.PREFIX + "/capabilities?bot=default"))
            save("error_403", get(client, "/sessions/s1/state?bot=other"))
            save("error_404", get(client, "/sessions/not-found/state?bot=default"))
            save("sse_owner_refused", client.get(api.PREFIX + "/sessions/s1/events?bot=default&wait=0",
                headers={**api.BOB, "Accept": "text/event-stream"}))
            holder.authority = None
            save("capabilities_no_authority", get(client, "/capabilities?bot=default"))
            save("error_503", get(client, "/sessions/s1/state?bot=default"))
            holder.authority = authority
            async def broken(actor, ref):
                raise RuntimeError("made-up failure")
            patch.setattr(authority, "resolve", broken)
            save("error_500", get(client, "/sessions/s1/state?bot=default"))
        # The compatibility modes still enter core's queue with the same stable submission identity.
        if queue_only:
            patch, watch, authority, live, client, holder = rig("queue_modes", running=True)
            with patch, client:
                api._open_tool(live, 3)
                for index, mode in enumerate(("queue", "steer", "auto"), 1):
                    request = {"client_id": "watch-contract-mode-" + mode, "text": "Plan a walk", "mode": mode}
                    route = api.PREFIX + "/sessions/s1/messages?bot=default"
                    response = client.post(route, json=request, headers=api.ALICE)
                    assert response.status_code == 202 and len(authority.submits) == index and not authority.steers
                    submission = authority.submits[-1][1]
                    assert submission.intent == "queue" and submission.request_id == "hq-watch:" + request["client_id"]
                    save("message_mode_" + mode, response, core_intent=submission.intent, core_request_id=submission.request_id)
                    repeated = save("message_mode_" + mode + "_duplicate", client.post(route, json=request, headers=api.ALICE))
                    assert repeated.json()["admission_id"] == response.json()["admission_id"]
                    assert len(authority.submits) == index and not authority.steers
                    if mode != "queue":
                        assert response.json()["fallback"] == "queue" and response.json()["fallback_reason"] == "steer_unavailable"
        # Changed Hermes signatures: exercise the plugin's real probe, never hand-build capabilities.
        for name, target in (("some_off", "submit"), ("older_hermes", "respond")):
            patch, watch, authority, live, client, holder = rig(name)
            with patch, client:
                patch.setattr(SessionAuthority, target, lambda self: None)
                watch.probe(refresh=True)
                save("capabilities_" + name, get(client, "/capabilities?bot=default"))
                if target == "submit":
                    save("error_501", client.post(api.PREFIX + "/sessions/s1/messages?bot=default", json=body, headers=api.ALICE))
        # Real target-bot consent and HTTP context from the plugin's registry fixture.
        with pytest.MonkeyPatch.context() as patch:
            gen = bot_tests.rig.__wrapped__(patch, Path(temporary) / "registry")
            registry = next(gen)
            try:
                (registry.homes["secondary"] / "config.yaml").write_text("plugins:\n  enabled: []\n")
                save("capabilities_consent_withheld", registry.client.get("/watch/v1/capabilities?bot=secondary", headers=registry.headers))
                save("sse_consent_refused", registry.client.get("/watch/v1/sessions/s1/events?bot=secondary&wait=0",
                    headers={**registry.headers, "Accept": "text/event-stream"}))
            finally:
                gen.close()
        # Events are fresh for each transport. All source frames go through SessionEvents.publish.
        for transport in ("poll", "sse"):
            patch, watch, authority, live, client, holder = rig(transport)
            with patch, client:
                stream = live.event_stream
                epoch, seq = stream.watermark()
                start = f"{epoch}:{seq}"
                def publish(kind, payload=None, **execution):
                    return api._publish(stream, "s1", kind, payload, **execution)
                publish("message.start", {}, execution_generation=3, admission_id="adm-1")
                publish("message.delta", {"text": "A trail "})
                publish("message.delta", {"text": "with trees 🌲"})
                publish("message.interim", {"text": "Checking the map"})
                publish("message.segment", {})
                publish("tool.start", {"tool_id": "tool-1", "name": "terminal", "args": {"command": "do not transmit"}})
                publish("tool.complete", {"tool_id": "tool-1", "name": "terminal", "result": "do not transmit"})
                publish("message.complete", {"text": "A trail with trees 🌲", "admission_id": "adm-1", "status": "complete", "outcome": "completed"})
                end = f"{epoch}:{stream.watermark()[1]}"
                original_bridge = watch.Bridge
                class WakeOnce(original_bridge):
                    async def wait(self, timeout):
                        self.close("contract_end")
                patch.setattr(watch, "Bridge", WakeOnce)
                def events(after=None, last=None):
                    headers = dict(api.ALICE)
                    if transport == "sse":
                        headers["Accept"] = "text/event-stream"
                    if last is not None:
                        headers["Last-Event-ID"] = last
                    query = "?bot=default&wait=0" + ("&after=" + after if after is not None else "")
                    return client.get(api.PREFIX + "/sessions/s1/events" + query, headers=headers)
                save(transport + "_turn", events(start))
                save(transport + "_resume", events(None, end) if transport == "sse" else events(end))
                save(transport + "_heartbeat", events(end))
                save(transport + "_gap", events("oldEpoch:0"))
                class Burst(original_bridge):
                    async def wait(self, timeout):
                        # One producer burst before the loop drains, no racing timer.
                        if not self.closed:
                            for n in range(8):
                                publish("message.delta", {"text": str(n)})
                        await super().wait(0)
                patch.setattr(watch, "Bridge", Burst)
                patch.setattr(watch, "QUEUE_MAX", 3)
                # Bridge's default is captured at definition time; explicitly pass the test budget.
                patch.setattr(watch, "Bridge", lambda loop: Burst(loop, limit=3))
                route = api.PREFIX + "/sessions/s1/events?bot=default&wait=1&after=" + end
                headers = {**api.ALICE, **({"Accept": "text/event-stream"} if transport == "sse" else {})}
                overflow = save(transport + "_overflow", client.get(route, headers=headers))
                if transport == "poll":
                    cursor = overflow.json()["cursor"]
                else:
                    cursor = [line[4:] for line in overflow.text.splitlines() if line.startswith("id: ")][-1]
                patch.setattr(watch, "Bridge", WakeOnce)
                save(transport + "_overflow_resume", events(cursor))
                assert watch.open_streams() == 0 and not stream.observers
                # Saturate the real registry with other callers; actual handler writes the 429.
                key = (authority.profile_id, "s1")
                for n in range(watch.STREAMS_PER_SESSION):
                    watch._register(key, "other-" + str(n), SimpleNamespace(), stream)
                try:
                    response = save(transport + "_error_429", events(end))
                    assert response.status_code == 429 and response.json()["error"] == "too_many_streams"
                except watch.WatchError as error:
                    # SSE registers after StreamingResponse sent 200 headers: this is a
                    # producer failure, not a JSON error response we may invent.
                    assert args.legacy_plugin and transport == "sse" and error.reason == "too_many_streams"
                    producer_failures["sse_error_429"] = {"exception": "WatchError", "reason": error.reason,
                        "intended_status": error.status, "body_recorded": False}
                finally:
                    watch._streams.clear()

    # Hash only actual producer sources, not private absolute paths or the host's git metadata.
    sources = ["watch_api.py", "test_watch_api.py", "test_watch_asks.py", "test_watch_asks_cards.py", "test_watch_bot_param.py"]
    document = {"format": 1, "core_commit": subprocess.check_output(
                    ["git", "-C", os.environ["HERMES_AGENT"], "rev-parse", "HEAD"], text=True).strip(),
                "plugin_commit": subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip(),
                "source_sha256": {name: hashlib.sha256((plugin / name).read_bytes()).hexdigest() for name in sources},
                "samples": samples, "producer_failures": producer_failures}
    encoded = json.dumps(document, indent=2, ensure_ascii=False, sort_keys=True) + "\n"
    if args.check:
        if not args.output.exists() or args.output.read_text() != encoded:
            print("FAIL: plugin contract samples drifted; regenerate and review the diff", file=sys.stderr)
            return 1
        print(f"PASS: {len(samples)} real-handler samples match exactly")
    else:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(encoded)
        print(f"Recorded {len(samples)} real-handler samples")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
