#!/bin/bash
# Exercises the actual iOS target against isolated accounts, never the active simulator.
# Supply --full for the entire upstream native test target, or pass individual suite names.
# The checks build once and test each device in its own job: HQ_TEST_ROOT is the folder they share, and HQ_TEST_STEP is
# build, iPhone-16 or iPad-mini-A17-Pro. Tests read source files at the path they were built at, so keep that path the same.
set -euo pipefail
cd "$(dirname "$0")/.."
# --fixtures starts fresh synthetic loopback services per device. Pass --full
# after it to include the ordinary native tests as well.
fixtures=()
if [[ ${1:-} == --fixtures ]]; then
  shift
  fixtures=(uv run --no-project --python 3.13 --with aiortc==1.14.0 --with 'aiohttp>=3.13,<4'
            python -B "$PWD/tests/ios-fixtures/run.py")
  if [[ $# == 0 ]]; then
    set -- PerformanceFixtureTests ConnectionLifecycleTests TransportPoolTests ConnectionReplayTests \
      LoopbackFixtureTests NousFixtureTests ThrowAwayCheckTests TicketPerSocketTests QuestionsLiveTests \
      ScreenLiveWireTests VoiceGatewayLiveTests VoiceLiveFixtureTests GatewayWordsLiveTests ShareFixtureTests \
      OnboardingFixtureTests LiveDemoGatewayTests PlaidLoopbackTests PlaidReplayTests GPTLiveWebRTCTests \
      'AppIconTests/writeDrawnIcons()' NousSheetTests
  fi
fi
change_suites() {
  find "$repo/native/changes" -path '*/Tests/*' -name '*.swift' -exec \
    sed -nE 's/^(@.*[^ ] +)?(nonisolated )?(final )?(struct|class|enum|extension) ([A-Za-z0-9_]+Tests).*/\5/p' {} + 2>/dev/null | sort -u
}
repo=$PWD
mkdir -p release
step=${HQ_TEST_STEP:-}
root=${HQ_TEST_ROOT:-$(mktemp -d "$PWD/release/mobile-tests.XXXXXXXX")}
mkdir -p "$root"
echo "Native test artifacts at $root"
if [[ -z $step || $step == build ]]; then
PYTHONPATH=scripts python3 - "$root" <<'PY'
from pathlib import Path
import sys
from workspace import assemble
src = Path(sys.argv[1]).resolve() / "src"
src.mkdir()
assemble(src, True)
PY
cd "$root/src"
xcodebuild build-for-testing -project HermesHQNative.xcodeproj -scheme HermesHQNative \
  -destination 'generic/platform=iOS Simulator' -configuration Debug -derivedDataPath "$root/derived" \
  -onlyUsePackageVersionsFromResolvedFile -jobs "${HQ_BUILD_JOBS:-10}" -quiet \
  CODE_SIGNING_ALLOWED=YES AD_HOC_CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM= CODE_SIGN_IDENTITY=- \
  CODE_SIGN_STYLE=Manual COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf ARCHS=arm64 \
  HQ_APP_BUNDLE_ID=com.hqbot.mobile.preview HQ_KEYCHAIN_SERVICE=com.hqbot.mobile.preview \
  HQ_URL_SCHEME=hqbot-mobile-preview HQ_URL_NAME=com.hqbot.mobile.preview 'HQ_BUNDLE_DISPLAY_NAME=HQ Bot'
fi
cd "$root/src"
runs=("$root"/derived/Build/Products/*.xctestrun)
[[ -f ${runs[0]} && ${#runs[@]} == 1 ]]
if [[ $step == build ]]; then exit; fi
runtime=${HQ_SIM_RUNTIME:-$(xcrun simctl list runtimes -j | python3 -c 'import json,sys
models = {"iPhone-16", "iPad-mini-A17-Pro"}
systems = [r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and ".iOS-" in r["identifier"]
           and models <= {d["identifier"].split(".")[-1] for d in r["supportedDeviceTypes"]}]
if not systems:
    sys.exit("Install an iOS simulator runtime supporting iPhone 16 and iPad mini (A17 Pro).")
print(max(systems, key=lambda r: (r["version"] == "26.5", tuple(map(int, r["version"].split(".")))))["identifier"])')}
if [[ $# == 0 ]]; then
  set -- ProofAccessJobsTests ProofClawAuditTests ProofClawConfigTests ProofClawLiveTests ProofClawCompatibilityTests OpenClawPolishTests ClawSessionsTests \
    ProofChatTests CardDiscoveryTests Hermes108Tests ProofWorkTests InlinePageTests TileThemeTests VoiceRecordSilenceTests \
    Hermes110AgentMachinesTests Hermes110ApprovalsTests Hermes110CatalogTests Hermes110ClipsTests \
    Hermes110ComposerTests Hermes110ComputerUseTests Hermes110ConnectorsTests Hermes110CopyBotsTests \
    Hermes110DictationLimitTests Hermes110GatewayListsTests Hermes110GeminiLiveTests Hermes110GeneratedVideoTests \
    Hermes110GoalTests Hermes110JobsTests Hermes110LiveVoiceAccessTests Hermes110MaintenanceTests \
    Hermes110ModelSettingsTests Hermes110ModelsTests Hermes110NoticesTests Hermes110OriginTests Hermes110OutcomeTests \
    Hermes110PluginsTests Hermes110ProjectAgentsTests Hermes110ProviderSignInTests Hermes110SSHTests \
    Hermes110SavedJobTests Hermes110SendsTests Hermes110SettingsTests Hermes110SkillsTests Hermes110SpokenApprovalTests \
    Hermes110SlashAttachmentsTests Hermes110SlashTests Hermes110SpeechProvidersTests Hermes110TerminalMachinesTests \
    Hermes110UnheardResultTests HistoryFallbackTests QuietTurnTests ReturnReadTests \
    'SessionTopPageTests/aFailedProbeUsesTheEarlyTopPageAPartialOneReadsInFull()' \
    QuestionCacheTests QuestionsScreenTests OpenClawThemeSyncTests \
    'TileWidgetStoreTests/previousChoicesResolveAfterRenamingAndReordering()' \
    'M9SettingsTests/kanbanTabIsFoundOnTheTabsPage()' 'UsageLimitsTests/expiredWindowsAreOmitted()'
  # A change in native/changes brings its own suites, so nobody has to edit the list above.
  while IFS= read -r suite; do set -- "$@" "$suite"; done < <(change_suites)
fi
# Speed suites time the app, so they run after the others and one test at a time. Name a new one *Perf*Tests.
# InlinePageTests joins them: beside other tests, iOS can take longer to start its web page than the test waits.
speed_suites=$(change_suites | grep Perf || true; echo InlinePageTests)
selection=()
speed=()
if [[ "$1" == --full ]]; then
  selection=(-only-testing:HermesHQNativeTests)
  for suite in $speed_suites; do
    selection+=("-skip-testing:HermesHQNativeTests/$suite")
    speed+=("-only-testing:HermesHQNativeTests/$suite")
  done
else
  for suite in "$@"; do
    if grep -qxF "${suite%%/*}" <<<"$speed_suites"; then
      speed+=("-only-testing:HermesHQNativeTests/$suite")
    else
      selection+=("-only-testing:HermesHQNativeTests/$suite")
    fi
  done
fi
run_device() (
  set -eu
  kind=$1
  device=$(xcrun simctl create "HQ Bot regression $kind $$" "com.apple.CoreSimulator.SimDeviceType.$kind" "$runtime")
  trap 'xcrun simctl shutdown "$device" >/dev/null 2>&1 || true; xcrun simctl delete "$device"' EXIT
  xcrun simctl boot "$device"
  xcrun simctl bootstatus "$device" >/dev/null
  echo "Testing $kind on $runtime"
  export HQ_FIXTURE_DEVICE="$device"
  run_tests() {
    local results=$1
    shift
    ${fixtures[@]+"${fixtures[@]}"} xcodebuild test-without-building -xctestrun "${runs[0]}" -destination "platform=iOS Simulator,id=$device" \
      -parallel-testing-enabled NO -resultBundlePath "$root/$results.xcresult" "$@"
  }
  code=0
  if [[ ${#selection[@]} != 0 ]]; then run_tests "$kind" "${selection[@]}" || code=$?; fi
  if [[ ${#speed[@]} != 0 ]]; then
    echo "Testing $kind speed suites"
    # Swift Testing runs suites side by side in one app, whatever xcodebuild is told. This sets its width to one.
    export TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1
    run_tests "$kind-speed" "${speed[@]}" || code=$?
  fi
  exit "$code"
)
status=0
for kind in ${step:-iPhone-16 iPad-mini-A17-Pro}; do
  # A failed first suite must not hide results on the second device.
  set +e
  run_device "$kind"
  code=$?
  set -e
  echo "RESULT $kind $code"
  if [[ $code != 0 ]]; then status=$code; fi
done
exit "$status"
