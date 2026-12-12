using System.Text.Json.Nodes;
using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.Sessions;

namespace Hermes.Core.Tests.Voice;

// Run the real RPC and transcript folds against the in-process chat fixture.
public sealed partial class MemoSendTests
{
    private static JsonObject BusyReceipt(string id) => new() { ["admission_id"] = id, ["status"] = "queued" };

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task EnablingManualThreadsLeavesBusySendsInThisChat(bool authority)
    {
        await using var rig = new Rig(_stores, authority: authority);
        await rig.Ready();
        var store = new ThreadStore(rig.Client.AccountId);
        store.WireParent(rig.Chat);
        Assert.True(rig.Chat.SupportsThreads);
        Assert.Null(rig.Chat.OnBusyThreadSend);
        Assert.False(store.ShouldRouteToBusyThread(rig.Chat));
        rig.Chat.DisableThreads();
        Assert.False(rig.Chat.SupportsThreads);
    }

    [Fact]
    public async Task BusyThreadKeepsWorkingAndItsQueuedFollowUpSurvivesClosingTheComposer()
    {
        await using var rig = new Rig(_stores);
        await rig.Ready();
        rig.Chat.IsThread = true;
        await rig.Chat.SendAsync("first");
        rig.Chat.Outgoing.Send("correct this");
        Assert.True(await Until(() => rig.Socket.Calls("session.redirect").Count == 1));
        rig.Chat.Outgoing.WithAlternateSend(() => rig.Chat.Outgoing.Send("next"));
        Assert.Equal("next", Assert.Single(rig.Composer.Queue.Items).Text);
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Socket.Calls("session.interrupt"));
        rig.Composer.Dispose();
        await rig.Socket.Emit("message.complete", new JsonObject { ["text"] = "first done" });
        await rig.Socket.Emit("session.info", new JsonObject { ["running"] = false });
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 2));
        Assert.Equal("next", rig.Socket.Calls("prompt.submit")[1].Str("text"));
    }

    [Fact]
    public async Task BusyAuthorityAcceptsNowAndOnlyTheServerDrains()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false },
            "prompt.submit" => BusyReceipt($"a{attempt}"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        await rig.Chat.SendAsync("first");
        rig.Composer.Send("next", queue: true);
        var queue = rig.Composer.Queue;
        Assert.True(await Until(() => queue.ServerItems.Any(m => m.Id == "a2")));
        var submitted = rig.Socket.Calls("prompt.submit")[1];
        Assert.True(submitted.Bool("queued"));
        Assert.Equal("ivy", submitted.Str("profile"));
        Assert.Equal("next", submitted.Str("text"));
        Assert.StartsWith("hq-local-user-queued-", submitted.Str("submission_id"));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(queue.Items);
        Assert.Empty(rig.Socket.Calls("session.redirect"));
        Assert.Empty(rig.Socket.Calls("session.interrupt"));
        Assert.Equal(["first"], Users(rig));

        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "a1", ["status"] = "started", ["text"] = "first" },
            new JsonObject { ["admission_id"] = "a2", ["input_id"] = submitted.Str("submission_id"), ["text"] = "next" },
            new JsonObject { ["admission_id"] = "a3", ["display_kind"] = "hidden", ["text"] = "hidden" }),
            ["queue_held"] = true });
        Assert.True(await Until(() => queue.ServerHeld));
        Assert.Equal("next", Assert.Single(queue.ServerItems).Text);
        queue.Resume();
        Assert.True(await Until(() => !queue.ServerHeld));
        Assert.Single(rig.Socket.Calls("prompt.resume_queue"));
        await rig.Socket.Emit("message.complete", new JsonObject { ["text"] = "first done" });
        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(), ["running"] = false });
        Assert.True(await Until(() => queue.ServerItems.Count == 0 && !rig.Chat.Busy));
        queue.DrainHead();
        Assert.Equal(2, rig.Socket.Calls("prompt.submit").Count);
    }

    [Fact]
    public async Task BusyAuthorityRestoresPendingFromSnapshotAndAcceptsExplicitlyUndeliveredCorrection()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["running"] = true, ["queue_held"] = false,
                ["pending"] = new JsonArray(new JsonObject { ["admission_id"] = "old", ["text"] = "existing" }) },
            "session.redirect" => new JsonObject { ["status"] = "rejected", ["delivered"] = false },
            "prompt.submit" => BusyReceipt("new"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        Assert.Equal("existing", Assert.Single(rig.Chat.Outgoing.ServerItems).Text);
        rig.Composer.Send("correction");
        Assert.True(await Until(() => rig.Chat.Outgoing.ServerItems.Any(m => m.Id == "new")));
        Assert.True(Assert.Single(rig.Socket.Calls("prompt.submit")).Bool("queued"));
        Assert.Single(rig.Socket.Calls("session.redirect"));
        Assert.Empty(rig.Chat.Outgoing.Items);
    }

    [Theory]
    [InlineData(false, true)]
    [InlineData(true, false)]
    public async Task BusyUnconfirmedRedirectNeverStartsASecondTurn(bool authority, bool drop)
    {
        await using var rig = new Rig(_stores, authority: authority);
        var store = new LostSends(LostFolder());
        rig.Chat.LostSends = store;
        rig.Socket.OnCall((method, p, attempt) => method == "session.redirect"
            ? drop ? throw new DropLink() : new JsonObject { ["status"] = "rejected" }
            : Loopback.Default(method, p, attempt));
        await rig.Ready();
        await rig.Chat.SendAsync("first");
        rig.Composer.Send("maybe already delivered");
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Text == "maybe already delivered"
            && m.Error == ChatSession.UnconfirmedMark && !m.IsPending)));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Chat.Outgoing.Items);
        Assert.Empty(rig.Chat.Outgoing.ServerItems);
        Assert.Single(rig.Socket.Calls("session.redirect"));
        Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.True(await Until(() => store.Entries(rig.Client.AccountId, "ivy", LostStored).Count == 1));
        await using var reopened = await Reopen(rig, store, LostRows());
        Assert.Contains(reopened.Messages, m => m.Text == "maybe already delivered" && m.Error == ChatSession.UnconfirmedMark);
    }

    [Fact]
    public async Task BusyUnconfirmedQueueReceiptCanBeConfirmedByInputIdAfterReopening()
    {
        await using var rig = new Rig(_stores, authority: true);
        var store = new LostSends(LostFolder());
        rig.Chat.LostSends = store;
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["running"] = true, ["queue_held"] = false },
            "prompt.submit" => new JsonObject { ["status"] = "unknown" },
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Composer.Send("next", queue: true);
        Assert.True(await Until(() => store.Entries(rig.Client.AccountId, "ivy", LostStored).Count == 1));
        var input = Assert.Single(rig.Socket.Calls("prompt.submit")).Str("submission_id");
        await using var reopened = await Reopen(rig, store, LostRows());
        Assert.Contains(reopened.Messages, m => m.Text == "next" && m.Error == ChatSession.UnconfirmedMark);
        await reopened.EnsureRuntimeAsync();
        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "a2", ["input_id"] = input, ["text"] = "next" }) });
        Assert.True(await Until(() => reopened.Outgoing.ServerItems.Count == 1
            && !reopened.Messages.Any(m => m.Error == ChatSession.UnconfirmedMark)));
        Assert.Empty(store.Entries(rig.Client.AccountId, "ivy", LostStored));
        Assert.Empty(reopened.Outgoing.Items);
        Assert.Single(rig.Socket.Calls("prompt.submit"));
    }

    [Fact]
    public async Task BusyQueueControlsUseAdmissionIdsAndDoNotFinishAnotherReply()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false },
            "prompt.cancel" => new JsonObject { ["admission_id"] = "a2", ["status"] = "terminal" },
            "prompt.steer_queued" => new JsonObject { ["admission_id"] = "a3", ["status"] = "started" },
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "a1" });
        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "a2", ["input_id"] = "hq-local-user-queued-one", ["text"] = "later" },
            new JsonObject { ["admission_id"] = "a3", ["input_id"] = "other-client", ["text"] = "now",
                ["controls"] = new JsonArray("steer") }) });
        var queue = rig.Chat.Outgoing;
        Assert.True(await Until(() => queue.ServerItems.Count == 2));
        Assert.False(queue.CanControlServerItem("a3", steer: false));
        Assert.False(queue.CanControlServerItem("a2", steer: true));
        await queue.ControlServerItemAsync("a2", steer: false);
        await queue.ControlServerItemAsync("a3", steer: true);
        Assert.Equal("a2", Assert.Single(rig.Socket.Calls("prompt.cancel")).Str("admission_id"));
        Assert.Equal("a3", Assert.Single(rig.Socket.Calls("prompt.steer_queued")).Str("admission_id"));
        await rig.Socket.Emit("message.complete", new JsonObject { ["admission_id"] = "a2", ["outcome"] = "cancelled" });
        await rig.Socket.Emit("message.complete", new JsonObject { ["admission_id"] = "a3", ["outcome"] = "steered" });
        Assert.True(await Until(() => queue.ServerItems.Count == 0));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Socket.Calls("prompt.submit"));
        Assert.Empty(rig.Socket.Calls("session.interrupt"));
    }

    [Fact]
    public async Task BusyRefusalKeepsOneLocalCopyAndSameSubmissionIdOnDrain()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid,
                ["queue_held"] = false, ["running"] = true },
            "prompt.submit" when attempt == 1 => throw new Refuse(4009, "busy"),
            "prompt.submit" => BusyReceipt("a2"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Socket.Delay("prompt.submit", TimeSpan.FromMilliseconds(200));
        rig.Composer.Send("try after the reply", queue: true);
        rig.Composer.Send("never skip the head", queue: true);
        var head = rig.Chat.Outgoing.Items[0];
        Assert.True(rig.Chat.Outgoing.IsSending(head.Id));
        Assert.True(await Until(() => !rig.Chat.Outgoing.IsSending(head.Id)));
        Assert.Equal(["try after the reply", "never skip the head"], rig.Chat.Outgoing.Items.Select(m => m.Text));
        Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Empty(rig.Chat.Outgoing.ServerItems);
        await rig.Socket.Emit("message.complete", new JsonObject { ["text"] = "done" });
        await rig.Socket.Emit("session.info", new JsonObject { ["running"] = false });
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 2));
        var calls = rig.Socket.Calls("prompt.submit");
        Assert.Equal(calls[0].Str("submission_id"), calls[1].Str("submission_id"));
        Assert.Equal("never skip the head", Assert.Single(rig.Chat.Outgoing.Items).Text);
    }

    [Fact]
    public async Task BusyStaleGenerationNeverRedirectsIntoTheNextReply()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid,
                ["queue_held"] = false, ["running"] = true, ["execution_generation"] = 41 },
            "session.redirect" => throw new Refuse(4001, "stale_generation"),
            "prompt.submit" => BusyReceipt("a2"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Composer.Send("for the first reply");
        Assert.True(await Until(() => rig.Chat.Outgoing.ServerItems.Any(m => m.Id == "a2")));
        Assert.Equal(41, Assert.Single(rig.Socket.Calls("session.redirect")).Int("execution_generation"));
        Assert.Single(rig.Socket.Calls("session.resume"));
        Assert.True(Assert.Single(rig.Socket.Calls("prompt.submit")).Bool("queued"));
    }

    [Fact]
    public async Task BusyBurstSubmitsOneAtATimeAndSnapshotCanBeatReceipt()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid,
                ["queue_held"] = false, ["running"] = true },
            "prompt.submit" => BusyReceipt($"a{attempt}"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Socket.Delay("prompt.submit", TimeSpan.FromMilliseconds(300));
        rig.Composer.Send("repeat", queue: true);
        rig.Composer.Send("repeat", queue: true);
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count >= 1));
        var first = Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Equal(2, rig.Chat.Outgoing.Items.Count);
        await rig.Socket.Emit("session.info", new JsonObject { ["pending"] = new JsonArray(
            new JsonObject { ["admission_id"] = "a1", ["text"] = "repeat", ["input_id"] = first.Str("submission_id") }) });
        Assert.True(await Until(() => rig.Chat.Outgoing.ServerItems.Count == 2));
        Assert.Empty(rig.Chat.Outgoing.Items);
        Assert.Equal(["a1", "a2"], rig.Chat.Outgoing.ServerItems.Select(i => i.Id));
        var calls = rig.Socket.Calls("prompt.submit");
        Assert.Equal(2, calls.Count);
        Assert.NotEqual(calls[0].Str("submission_id"), calls[1].Str("submission_id"));
    }

    [Theory]
    [InlineData("busy")]
    [InlineData("owner")]
    [InlineData("queue_full")]
    public async Task BusyRefusedComposerHeadRetriesWithOneSubmissionId(string reason)
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Chat.OwnerWaitWindow = TimeSpan.Zero;
        rig.Chat.BusyRetryWindow = TimeSpan.Zero;
        rig.Chat.Outgoing.DrainFallback = TimeSpan.FromMilliseconds(500);
        var refusals = reason == "busy" ? 2 : 1;
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false },
            "prompt.submit" when attempt <= refusals => throw reason switch
            {
                "busy" => new Refuse(4009, "busy"),
                "owner" => OwnerBusyRefusal("a rewind or attachment cannot join its queue"),
                _ => new Refuse(4001, "queue_full", new JsonObject { ["reason"] = "queue_full" }),
            },
            "prompt.submit" => BusyReceipt("accepted"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Composer.Send("keep this");
        Assert.True(await Until(() => rig.Chat.Outgoing.Items.Count == 1));
        Assert.Equal("keep this", Assert.Single(rig.Chat.Outgoing.Items).Text);
        Assert.Empty(Users(rig));
        Assert.Empty(rig.Drafts);
        Assert.Null(rig.Chat.SendFailure);
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == refusals + 1));
        var calls = rig.Socket.Calls("prompt.submit");
        Assert.Single(calls.Select(p => p.Str("submission_id")).Distinct());
        Assert.True(calls[^1].Bool("queued"));
        Assert.Empty(rig.Chat.Outgoing.Items);
        Assert.Single(Users(rig));
    }

    [Fact]
    public async Task BusyFullAuthorityQueueRechecksTheHeadWhileTheReplyContinues()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Chat.Outgoing.DrainFallback = TimeSpan.FromMilliseconds(200);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["queue_held"] = false, ["running"] = true },
            "prompt.submit" when attempt == 1 => throw new Refuse(4001, "queue_full"),
            "prompt.submit" => BusyReceipt($"a{attempt}"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Composer.Send("first", queue: true);
        rig.Composer.Send("second", queue: true);
        Assert.True(await Until(() => rig.Chat.Outgoing.ServerItems.Count == 2));
        var calls = rig.Socket.Calls("prompt.submit");
        Assert.Equal(["first", "first", "second"], calls.Select(p => p.Str("text")));
        Assert.Equal(calls[0].Str("submission_id"), calls[1].Str("submission_id"));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Drafts);
        Assert.Empty(rig.Chat.Outgoing.Items);
    }

    [Fact]
    public async Task BusyComposerStopCancelsTheShortRetryBeforeItSendsAgain()
    {
        await using var rig = new Rig(_stores);
        rig.Socket.OnCall((method, p, attempt) => method == "prompt.submit" ? throw new Refuse(4009, "busy")
            : Loopback.Default(method, p, attempt));
        await rig.Ready();
        rig.Composer.Send("cancel this");
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        await rig.Chat.StopAsync();
        Assert.True(await Until(() => rig.Drafts.Count == 1));
        Assert.Single(rig.Socket.Calls("prompt.submit"));
        Assert.Empty(rig.Chat.Outgoing.Items);
    }

    [Fact]
    public async Task BusyStopAndSendDoesNotHoldAcceptedServerWork()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["running"] = true,
                ["queue_held"] = false, ["execution_generation"] = 3, ["pending"] = new JsonArray(
                    new JsonObject { ["admission_id"] = "a1", ["text"] = "already admitted" }) },
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        var queue = rig.Chat.Outgoing;
        queue.Send("prompt", display: "title");
        queue.SendNow(Assert.Single(queue.Items).Id);
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        Assert.False(Assert.Single(rig.Socket.Calls("session.interrupt")).ContainsKey("hold_queue"));
        Assert.Equal("already admitted", Assert.Single(queue.ServerItems).Text);
        Assert.False(queue.ServerHeld);
        Assert.False(rig.Chat.ServerQueueHeld);
    }

    [Fact]
    public async Task BusyResumeAfterStopStreamsTheNextAdmissionWithoutANewLocalSend()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid, ["running"] = true,
                ["queue_held"] = false, ["execution_generation"] = 3, ["pending"] = new JsonArray(
                    new JsonObject { ["admission_id"] = "a1", ["text"] = "on deck", ["input_id"] = "hq-local-user-queued-one" }) },
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        await rig.Chat.StopAsync();
        Assert.True(rig.Chat.Outgoing.ServerHeld);
        Assert.True(Assert.Single(rig.Socket.Calls("session.interrupt")).Bool("hold_queue"));
        rig.Chat.Outgoing.Resume();
        Assert.True(await Until(() => !rig.Chat.Outgoing.ServerHeld));
        Assert.False(rig.Chat.TurnInterrupted);
        await rig.Socket.Emit("message.start", new JsonObject { ["admission_id"] = "a1" });
        await rig.Socket.Emit("message.delta", new JsonObject { ["text"] = "resumed reply" });
        Assert.True(await Until(() => rig.Chat.Messages.Any(m => m.Text == "resumed reply" && m.IsStreaming)));
        Assert.True(rig.Chat.Busy);
        Assert.Empty(rig.Chat.Outgoing.ServerItems);
        Assert.Empty(rig.Socket.Calls("prompt.submit"));
    }

    [Fact]
    public async Task BusyStopWhileAdmittingKeepsTheTailParked()
    {
        await using var rig = new Rig(_stores, authority: true);
        rig.Socket.OnCall((method, p, attempt) => method switch
        {
            "session.resume" => new JsonObject { ["session_id"] = VoiceFakeClient.Rid,
                ["queue_held"] = false, ["running"] = true },
            "prompt.submit" => BusyReceipt("a2"),
            _ => Loopback.Default(method, p, attempt)
        });
        await rig.Ready();
        rig.Socket.Delay("prompt.submit", TimeSpan.FromMilliseconds(200));
        rig.Composer.Send("now", queue: true);
        rig.Composer.Send("later", queue: true);
        Assert.True(await Until(() => rig.Socket.Calls("prompt.submit").Count == 1));
        await rig.Chat.StopAsync();
        Assert.True(Assert.Single(rig.Socket.Calls("session.interrupt")).Bool("hold_queue"));
        Assert.True(await Until(() => rig.Chat.Outgoing.ServerItems.Count == 1));
        Assert.True(rig.Chat.Outgoing.ServerHeld);
        Assert.True(rig.Chat.Outgoing.Parked);
        Assert.Equal("later", Assert.Single(rig.Chat.Outgoing.Items).Text);
        Assert.Single(rig.Socket.Calls("prompt.submit"));
    }
}
