using Hermes.Core.Composer;

namespace Hermes.Core.PhoneCalls;

/// Parameters for initiating a phone call.
public sealed record PhoneStartIntent(
    string To,
    string Goal,
    string? TargetName = null,
    PhoneVoicemailChoice Voicemail = PhoneVoicemailChoice.HangUp,
    string? ChatProfile = null,
    string? ChatSessionId = null);

/// Keeps one stable samplehost `Idempotency-Key` across retries of the same dial intent (`PhoneStartRetry`).
public sealed class PhoneStartRetry
{
    private string? _signature;
    private string? _key;

    public string KeyFor(PhoneStartIntent intent)
    {
        var sig = $"{intent.To.Trim()}|{intent.Goal.Trim()}|{intent.Voicemail}";
        if (_signature != sig || _key == null)
        {
            _signature = sig;
            _key = "hermes-call-" + Guid.NewGuid().ToString("N");
        }
        return _key;
    }

    public void Reset()
    {
        _signature = null;
        _key = null;
    }
}

/// Per-account phone call state machine & signaling controller (`App/PhoneCalls/PhoneCallController.swift` port).
public sealed class PhoneCallController
{
    private readonly string _accountId;
    private readonly IsamplehostApi _api;
    private readonly IPhoneKeyStore _keys;
    private readonly IPhoneHistoryStore _historyStore;
    private readonly IKeyValueStore? _setupStore;
    private readonly Func<DateTimeOffset> _clock;
    private readonly PhoneStartRetry _retry = new();

    private readonly List<PhoneCallRecord> _history = [];
    private readonly List<PhoneTranscriptLine> _pendingOwnerLines = [];
    private readonly Dictionary<string, string> _localAnswers = new(StringComparer.Ordinal);
    private PhoneSetup _setup = new();
    private volatile bool _purged;

    public event Action? Changed;

    public PhoneCallController(
        string accountId,
        IsamplehostApi api,
        IPhoneKeyStore keys,
        IPhoneHistoryStore historyStore,
        IKeyValueStore? setupStore = null,
        Func<DateTimeOffset>? clock = null)
    {
        _accountId = accountId;
        _api = api;
        _keys = keys;
        _historyStore = historyStore;
        _setupStore = setupStore;
        _clock = clock ?? (() => DateTimeOffset.UtcNow);

        LoadSetup();
        _history.AddRange(_historyStore.Load(_accountId));
    }

    public string AccountId => _accountId;
    public PhoneSetup Setup => _setup;
    public bool HasApiKey => !string.IsNullOrWhiteSpace(_keys.ReadKey(_accountId));
    public bool IsReady => HasApiKey && _setup.HasRequiredFields;
    public PhoneCallRecord? ActiveCall { get; private set; }
    public IReadOnlyList<PhoneCallRecord> History => _history;

    public void SaveApiKey(string apiKey)
    {
        if (_purged) return;
        _keys.SaveKey(_accountId, apiKey);
        Changed?.Invoke();
    }

    public void RemoveApiKey()
    {
        _keys.DeleteKey(_accountId);
        Changed?.Invoke();
    }

    public void SaveSetup(PhoneSetup setup)
    {
        if (_purged) return;
        _setup = setup;
        _setupStore?.Set(SetupStorageKey, setup.ToJson().ToJsonString());
        Changed?.Invoke();
    }

    public PhoneCallRecord? FindCall(string callId) =>
        ActiveCall?.Id == callId ? ActiveCall : _history.FirstOrDefault(c => c.Id == callId);

    /// Validates, matches assistant recording preference, and places an outbound call.
    public async Task<PhoneCallRecord> DialAsync(PhoneStartIntent intent, CancellationToken ct = default)
    {
        if (_purged)
            throw new OperationCanceledException("Account has been signed out.");
        if (ActiveCall is { IsActive: true })
            throw new InvalidOperationException("Another phone call is already in progress.");

        var apiKey = _keys.ReadKey(_accountId);
        if (string.IsNullOrWhiteSpace(apiKey))
            throw new samplehostException(samplehostErrorKind.NoKey, "Add your samplehost API key in Phone Settings first.");
        if (!_setup.HasRequiredFields)
            throw new InvalidOperationException("Finish Phone Settings (From number, Voice connection, and Assistant) before calling.");

        var to = PhoneFormatting.NormalizeDestination(intent.To)
            ?? throw new ArgumentException("Enter a valid phone number (for example, +15550100123).", nameof(intent));
        var goal = intent.Goal.Trim();
        if (goal.Length == 0)
            throw new ArgumentException("Describe what the call should accomplish.", nameof(intent));
        if (goal.Length > PhoneLimits.MaxGoalChars) goal = goal[..PhoneLimits.MaxGoalChars];

        var targetName = intent.TargetName?.Trim();
        if (targetName is { Length: > PhoneLimits.MaxNameChars }) targetName = targetName[..PhoneLimits.MaxNameChars];

        _pendingOwnerLines.Clear();
        _localAnswers.Clear();

        var call = new PhoneCallRecord
        {
            Id = Guid.NewGuid().ToString("N")[..12],
            AccountId = _accountId,
            To = to,
            TargetName = string.IsNullOrEmpty(targetName) ? null : targetName,
            Goal = goal,
            Voicemail = intent.Voicemail,
            State = PhoneCallState.Dialing,
            StartedAt = _clock(),
            ChatProfile = intent.ChatProfile,
            ChatSessionId = intent.ChatSessionId,
        };
        ActiveCall = call;
        Changed?.Invoke();

        try
        {
            // Match assistant recording setting before dialing (`PhoneCallController.swift` invariant).
            await _api.MatchRecordingAsync(apiKey, _setup.AssistantId!, _setup.RecordCalls, ct);

            var req = new PhoneDialRequest(
                To: to,
                From: _setup.FromNumber!,
                ConnectionId: _setup.ConnectionId!,
                AssistantId: _setup.AssistantId!,
                Goal: goal,
                TargetName: call.TargetName,
                Voicemail: intent.Voicemail,
                OwnerName: _setup.OwnerName,
                Record: _setup.RecordCalls,
                IdempotencyKey: _retry.KeyFor(intent));

            var dialed = await _api.DialAsync(apiKey, req, ct);
            _retry.Reset();
            if (_purged)
            {
                if (!string.IsNullOrWhiteSpace(dialed.CallControlId))
                {
                    try { await _api.HangupAsync(apiKey, dialed.CallControlId, CancellationToken.None); }
                    catch (Exception) { }
                }
                throw new OperationCanceledException("Account has been signed out.");
            }
            ActiveCall = call with
            {
                State = PhoneCallState.Ringing,
                CallControlId = dialed.CallControlId,
                CallLegId = dialed.CallLegId,
            };
            Changed?.Invoke();
            return ActiveCall;
        }
        catch (Exception ex) when (!_purged)
        {
            var reason = PhoneMessages.Format(ex, apiKey);
            ActiveCall = FinalizeCall(call, PhoneOutcome.CouldNotConnect(reason), PhoneLocalEnd.None, error: reason);
            throw;
        }
    }

    /// Polls samplehost call status, events, conversation transcript, and enforces ring/safety timeouts.
    public async Task<PhoneCallRecord?> RefreshActiveAsync(CancellationToken ct = default)
    {
        if (_purged || ActiveCall is not { IsActive: true } call) return _purged ? null : ActiveCall;
        var apiKey = _keys.ReadKey(_accountId);
        if (string.IsNullOrWhiteSpace(apiKey) || string.IsNullOrWhiteSpace(call.CallControlId)) return call;

        var now = _clock();
        var status = await _api.CallStatusAsync(apiKey, call.CallControlId, ct);
        if (_purged) return null;
        var events = !string.IsNullOrWhiteSpace(call.CallLegId)
            ? await _api.CallEventsAsync(apiKey, call.CallLegId, ct)
            : [];
        if (_purged) return null;

        var convId = call.ConversationId ?? await _api.ConversationIdAsync(apiKey, call.CallControlId, ct);
        if (_purged) return null;
        var lines = call.Lines;
        var pendingQ = call.PendingQuestion;
        var qas = call.QAs;

        if (!string.IsNullOrWhiteSpace(convId))
        {
            var msgs = await _api.MessagesAsync(apiKey, convId, ct);
            if (_purged) return null;
            var snap = PhoneTranscript.Read(msgs, _pendingOwnerLines, _localAnswers);
            lines = snap.Lines;
            pendingQ = snap.PendingQuestion;
            qas = snap.QAs;
        }

        var answeredAt = call.AnsweredAt ?? status?.AnsweredAt
            ?? (status?.State is "active" or "answered" or "connected" ? now : (DateTimeOffset?)null)
            ?? (lines.Count > 0 ? now : (DateTimeOffset?)null);
        var voicemailDetected = call.VoicemailDetected
            || events.Any(e => e.MachineResult?.Contains("machine", StringComparison.OrdinalIgnoreCase) == true);

        // Enforce 30-minute safety stop when live.
        if (answeredAt != null && (now - answeredAt.Value).TotalSeconds >= PhoneLimits.MaxCallSeconds)
        {
            ActiveCall = call with { ConversationId = convId, AnsweredAt = answeredAt, Lines = lines, PendingQuestion = pendingQ, QAs = qas };
            return await HangupAsync(PhoneLocalEnd.SafetyStop, ct);
        }

        // Enforce 45-second ring timeout when still ringing unanswered.
        if (answeredAt == null && (now - call.StartedAt).TotalSeconds >= PhoneLimits.RingTimeoutSeconds)
        {
            ActiveCall = call with { ConversationId = convId, Lines = lines, PendingQuestion = pendingQ, QAs = qas };
            return await HangupAsync(PhoneLocalEnd.RingTimeout, ct);
        }

        if (status is { IsAlive: false } || call.State == PhoneCallState.Ending)
        {
            var outcome = PhoneVerdict.Derive(events, status, call.LocalEnd, lines, answeredAt != null);
            string? summary = call.Summary;
            if (!string.IsNullOrWhiteSpace(convId))
            {
                try { summary = (await _api.ConversationSummaryAsync(apiKey, convId, ct))?.Summary ?? summary; }
                catch (Exception) { /* summary insight is optional */ }
            }
            if (_purged) return null;
            var updated = call with
            {
                ConversationId = convId,
                AnsweredAt = answeredAt,
                Lines = lines,
                PendingQuestion = null,
                QAs = qas,
                Summary = summary,
                VoicemailDetected = voicemailDetected || outcome.Kind == PhoneOutcomeKind.Voicemail,
            };
            ActiveCall = FinalizeCall(updated, outcome, call.LocalEnd);
            return ActiveCall;
        }

        var nextState = call.State == PhoneCallState.OnHold
            ? PhoneCallState.OnHold
            : answeredAt != null
                ? PhoneCallState.Connected
                : PhoneCallState.Ringing;

        ActiveCall = call with
        {
            State = nextState,
            ConversationId = convId,
            AnsweredAt = answeredAt,
            Lines = lines,
            PendingQuestion = pendingQ,
            QAs = qas,
            VoicemailDetected = voicemailDetected,
        };
        Changed?.Invoke();
        return ActiveCall;
    }

    public async Task AnswerQuestionAsync(string toolCallId, string answer, CancellationToken ct = default)
    {
        var clean = answer.Trim();
        if (clean.Length == 0 || ActiveCall is not { IsActive: true } call) return;
        var apiKey = _keys.ReadKey(_accountId);
        if (string.IsNullOrWhiteSpace(apiKey) || string.IsNullOrWhiteSpace(call.ConversationId)) return;

        _localAnswers[toolCallId] = clean;
        var pendingLine = new PhoneTranscriptLine("you-" + Guid.NewGuid().ToString("N")[..8], PhoneSpeaker.You, clean, _clock(), Pending: true);
        _pendingOwnerLines.Add(pendingLine);
        var updatedQas = call.PendingQuestion?.ToolCallId == toolCallId
            ? call.QAs.Append(new PhoneQA(call.PendingQuestion.Question, clean)).ToList()
            : call.QAs;
        ActiveCall = call with
        {
            PendingQuestion = call.PendingQuestion?.ToolCallId == toolCallId ? null : call.PendingQuestion,
            QAs = updatedQas,
            Lines = [.. call.Lines, pendingLine],
        };
        Changed?.Invoke();

        try
        {
            await _api.DeliverAnswerAsync(apiKey, call.ConversationId, toolCallId, clean, ct);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            _localAnswers.Remove(toolCallId);
            _pendingOwnerLines.Remove(pendingLine);
            if (ActiveCall is { Id: var id } cur && id == call.Id)
            {
                ActiveCall = cur with
                {
                    PendingQuestion = call.PendingQuestion,
                    QAs = call.QAs,
                    Lines = cur.Lines.Where(l => l.Id != pendingLine.Id).ToList(),
                    Error = ex.Message,
                };
                Changed?.Invoke();
            }
        }
    }

    public async Task TellAssistantAsync(string instruction, CancellationToken ct = default)
    {
        var clean = instruction.Trim();
        if (clean.Length == 0 || ActiveCall is not { IsActive: true } call) return;
        var apiKey = _keys.ReadKey(_accountId);
        if (string.IsNullOrWhiteSpace(apiKey) || string.IsNullOrWhiteSpace(call.ConversationId)) return;

        var pendingLine = new PhoneTranscriptLine("you-" + Guid.NewGuid().ToString("N")[..8], PhoneSpeaker.You, clean, _clock(), Pending: true);
        _pendingOwnerLines.Add(pendingLine);
        ActiveCall = call with { Lines = [.. call.Lines, pendingLine] };
        Changed?.Invoke();

        try
        {
            await _api.SendOwnerMessageAsync(apiKey, call.ConversationId, clean, ct);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            _pendingOwnerLines.Remove(pendingLine);
            if (ActiveCall is { Id: var id } cur && id == call.Id)
            {
                ActiveCall = cur with
                {
                    Lines = cur.Lines.Where(l => l.Id != pendingLine.Id).ToList(),
                    Error = ex.Message,
                };
                Changed?.Invoke();
            }
        }
    }

    public async Task ToggleMuteAsync(CancellationToken ct = default)
    {
        if (ActiveCall is not { IsLive: true } call || string.IsNullOrWhiteSpace(call.CallControlId)) return;
        var apiKey = _keys.ReadKey(_accountId);
        if (string.IsNullOrWhiteSpace(apiKey)) return;

        var nextMuted = !call.IsMuted;
        try
        {
            await _api.SetMuteAsync(apiKey, call.CallControlId, nextMuted, ct);
            if (ActiveCall is { Id: var id } cur && id == call.Id)
            {
                ActiveCall = cur with { IsMuted = nextMuted };
                Changed?.Invoke();
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            if (ActiveCall is { Id: var id } cur && id == call.Id)
            {
                ActiveCall = cur with { Error = ex.Message };
                Changed?.Invoke();
            }
        }
    }

    public async Task ToggleHoldAsync(CancellationToken ct = default)
    {
        if (ActiveCall is not { IsLive: true } call || string.IsNullOrWhiteSpace(call.CallControlId)) return;
        var apiKey = _keys.ReadKey(_accountId);
        if (string.IsNullOrWhiteSpace(apiKey)) return;

        var nextHold = !call.IsOnHold;
        try
        {
            await _api.SetHoldAsync(apiKey, call.CallControlId, nextHold, ct);
            if (ActiveCall is { Id: var id } cur && id == call.Id)
            {
                ActiveCall = cur with { State = nextHold ? PhoneCallState.OnHold : PhoneCallState.Connected };
                Changed?.Invoke();
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            if (ActiveCall is { Id: var id } cur && id == call.Id)
            {
                ActiveCall = cur with { Error = ex.Message };
                Changed?.Invoke();
            }
        }
    }

    public async Task<PhoneCallRecord?> HangupAsync(PhoneLocalEnd localEnd = PhoneLocalEnd.YouHungUp, CancellationToken ct = default)
    {
        if (_purged || ActiveCall is not { IsActive: true } call) return _purged ? null : ActiveCall;
        ActiveCall = call with { State = PhoneCallState.Ending, LocalEnd = localEnd };
        Changed?.Invoke();

        var apiKey = _keys.ReadKey(_accountId);
        if (!string.IsNullOrWhiteSpace(apiKey) && !string.IsNullOrWhiteSpace(call.CallControlId))
        {
            try { await _api.HangupAsync(apiKey, call.CallControlId, ct); }
            catch (Exception) { /* hangup best-effort if remote already disconnected */ }
        }

        if (_purged)
        {
            ActiveCall = null;
            return null;
        }

        var outcome = localEnd == PhoneLocalEnd.RingTimeout && call.AnsweredAt == null
            ? PhoneOutcome.NoAnswer
            : call.VoicemailDetected
                ? PhoneOutcome.Voicemail
                : PhoneOutcome.Finished;
        ActiveCall = FinalizeCall(ActiveCall, outcome, localEnd);
        return ActiveCall;
    }

    /// Delivers finished call summary results to their originating chats when `SendResultsToChat` is enabled.
    public async Task<int> DeliverPendingResultsAsync(Func<string, string, string, Task<bool>> sendToChat, CancellationToken ct = default)
    {
        if (_purged) return 0;
        var delivered = 0;
        var apiKey = _keys.ReadKey(_accountId);
        for (var i = 0; i < _history.Count; i++)
        {
            if (_purged) return 0;
            ct.ThrowIfCancellationRequested();
            var call = _history[i];
            if (call.ResultDelivery != PhoneResultDeliveryState.Pending) continue;
            if (string.IsNullOrWhiteSpace(call.ChatProfile) || string.IsNullOrWhiteSpace(call.ChatSessionId))
            {
                _history[i] = call with { ResultDelivery = PhoneResultDeliveryState.Skipped };
                continue;
            }
            var body = PhoneResultMessage.Format(call, apiKey);
            if (await sendToChat(call.ChatProfile!, call.ChatSessionId!, body))
            {
                if (_purged) return 0;
                if (i < _history.Count && _history[i].Id == call.Id)
                {
                    _history[i] = call with { ResultDelivery = PhoneResultDeliveryState.Delivered };
                    delivered++;
                }
            }
        }
        if (_purged) return 0;
        if (delivered > 0)
        {
            _historyStore.Save(_accountId, _history);
            Changed?.Invoke();
        }
        return delivered;
    }

    public bool DeleteCall(string callId)
    {
        if (_purged) return false;
        var removed = _history.RemoveAll(c => c.Id == callId) > 0;
        if (removed)
        {
            _historyStore.Save(_accountId, _history);
            Changed?.Invoke();
        }
        return removed;
    }

    public void ClearHistory()
    {
        _history.Clear();
        _historyStore.Clear(_accountId);
        Changed?.Invoke();
    }

    public async Task EndAllAsync()
    {
        if (ActiveCall is { IsActive: true })
            await HangupAsync(PhoneLocalEnd.YouHungUp);
    }

    /// Synchronously marks this controller purged, wipes API key, call history, and phone setup
    /// from memory and disk so no in-flight hangup/poll/delivery can re-persist deleted data,
    /// then sends a best-effort hangup for any active call using the captured key.
    public async Task PurgeAndEndAsync(CancellationToken ct = default)
    {
        _purged = true;
        var active = ActiveCall;
        var apiKey = _keys.ReadKey(_accountId);

        ActiveCall = null;
        _history.Clear();
        _pendingOwnerLines.Clear();
        _localAnswers.Clear();
        _setup = new PhoneSetup();

        _keys.DeleteKey(_accountId);
        _historyStore.Clear(_accountId);
        _setupStore?.Set(SetupStorageKey, null);
        Changed?.Invoke();

        if (active is { IsActive: true }
            && !string.IsNullOrWhiteSpace(apiKey)
            && !string.IsNullOrWhiteSpace(active.CallControlId))
        {
            try { await _api.HangupAsync(apiKey, active.CallControlId, ct); }
            catch (Exception) { /* best-effort remote hangup on sign-out */ }
        }
    }

    private PhoneCallRecord FinalizeCall(PhoneCallRecord call, PhoneOutcome outcome, PhoneLocalEnd localEnd, string? error = null)
    {
        var shouldDeliver = _setup.SendResultsToChat
            && !string.IsNullOrWhiteSpace(call.ChatProfile)
            && !string.IsNullOrWhiteSpace(call.ChatSessionId);

        var finalized = call with
        {
            State = PhoneCallState.Ended,
            EndedAt = call.EndedAt ?? _clock(),
            Outcome = outcome,
            LocalEnd = localEnd,
            PendingQuestion = null,
            Error = error ?? call.Error,
            ResultDelivery = shouldDeliver ? PhoneResultDeliveryState.Pending : PhoneResultDeliveryState.Skipped,
        };

        if (_purged)
        {
            _history.Clear();
            _pendingOwnerLines.Clear();
            _localAnswers.Clear();
            return finalized;
        }

        _history.RemoveAll(c => c.Id == finalized.Id);
        _history.Insert(0, finalized);
        if (_history.Count > PhoneLimits.MaxHistoryCalls)
            _history.RemoveRange(PhoneLimits.MaxHistoryCalls, _history.Count - PhoneLimits.MaxHistoryCalls);
        _historyStore.Save(_accountId, _history);
        _pendingOwnerLines.Clear();
        _localAnswers.Clear();
        Changed?.Invoke();
        return finalized;
    }

    private string SetupStorageKey => "phone.setup." + _accountId;

    private void LoadSetup()
    {
        if (_setupStore?.Get(SetupStorageKey) is { Length: > 0 } raw && J.Parse(raw) is { } node)
            _setup = PhoneSetup.FromJson(node);
    }
}
