#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h:h}"
OUT="${COS_FOUNDATION_DIST_DIR:-$ROOT/dist/control2-foundation}"
LAB_VERSION="${COS_FOUNDATION_VERSION:-0.1.9}"; LAB_BUILD="${COS_FOUNDATION_BUILD:-10}"
LAB_NAME="${COS_FOUNDATION_NAME:-COS Control Work Preview $LAB_VERSION}"; LAB_ID="${COS_FOUNDATION_BUNDLE_ID:-com.gotcos.COSControl.WorkPreview019}"
APP="${COS_FOUNDATION_APP_PATH:-${COS_FOUNDATION_APP_DIR:-$HOME/Library/Caches/COS Control Work Preview 0.1.9}/COS Control Foundation Lab.app}"
mkdir -p "$OUT" "$APP/Contents/MacOS" "$APP/Contents/Resources"
"$ROOT/Tests/compile-guard.sh" swiftc -target arm64-apple-macosx14.0 -swift-version 6 -strict-concurrency=complete \
  "$ROOT/HelperSources/main.swift" "$ROOT/HelperSources/ProviderStatusCore.swift" "$ROOT/HelperSources/PairingCore.swift" "$ROOT/HelperSources/SessionUsageCollector.swift" "$ROOT/Sources/SessionUsageCore.swift" "$ROOT/Sources/WorkSessionLinks.swift" -framework Security -framework AppKit \
  -o "$APP/Contents/Resources/cos-control-helper"
"$ROOT/Tests/compile-guard.sh" swiftc -target arm64-apple-macosx14.0 -swift-version 6 -strict-concurrency=complete -parse-as-library \
  "$ROOT/Sources/Models.swift" "$ROOT/Sources/InstallCohort.swift" "$ROOT/Sources/HelperClient.swift" "$ROOT/Sources/ControllerModel.swift" "$ROOT/Sources/SessionUsageCore.swift" "$ROOT/Sources/SettingsRules.swift" "$ROOT/Sources/SettingsHubCatalog.swift" "$ROOT/Sources/SettingsHubViews.swift" "$ROOT/Sources/SessionUsageView.swift" "$ROOT/Sources/SetupAssistant.swift" \
  "$ROOT/Sources/AppQuit.swift" "$ROOT/Sources/MacRecordingCore.swift" "$ROOT/Sources/MacAudioCapture.swift" "$ROOT/Sources/MacRecording.swift" "$ROOT/Sources/MacDictationCore.swift" "$ROOT/Sources/MacDictation.swift" \
  "$ROOT/Sources/COSBrand.swift" "$ROOT/Sources/COSMotion.swift" "$ROOT/Sources/COSConfirm.swift" \
  "$ROOT/Sources/Views.swift" "$ROOT/Sources/ActivityWindow.swift" "$ROOT/Sources/COSMoleculeCore.swift" "$ROOT/Sources/COSMoleculeMark.swift" "$ROOT/Sources/MessageReplyView.swift" "$ROOT/Sources/ActivityMeetings.swift" "$ROOT/Sources/MeetingSpeakerPolicy.swift" "$ROOT/Sources/MeetingAskCore.swift" "$ROOT/Sources/MeetingAsk.swift" \
  "$ROOT/Sources/COSMarkdownParser.swift" "$ROOT/Sources/COSMarkdown.swift" "$ROOT/Sources/SessionLiveFeed.swift" "$ROOT/Sources/SessionPreviews.swift" "$ROOT/Sources/TodaySummaryHeadline.swift" "$ROOT/Sources/LensAnswerStructure.swift" "$ROOT/Sources/SessionReplyLinks.swift" "$ROOT/Sources/LiveTranscript.swift" "$ROOT/Sources/DropIt.swift" "$ROOT/Sources/DropItViews.swift" "$ROOT/Sources/DropItP2.swift" "$ROOT/Sources/DropItP2Views.swift" "$ROOT/Sources/CalendarSource.swift" "$ROOT/Sources/CalendarSnapshotCore.swift" "$ROOT/Sources/WebKeyCore.swift" "$ROOT/Sources/WebKeyViews.swift" \
  "$ROOT/Sources/SessionPet.swift" "$ROOT/Sources/Control2Foundation.swift" "$ROOT/Sources/WorkHandoffStore.swift" "$ROOT/Sources/KeyLanes.swift" "$ROOT/Sources/KeyLanesViews.swift" "$ROOT/Sources/WorkSessionLinks.swift" "$ROOT/Sources/WorkProgress.swift" "$ROOT/Sources/WorkCardFiles.swift" "$ROOT/Sources/WorkProgressTracker.swift" "$ROOT/Sources/WorkTrackingViews.swift" "$ROOT/Sources/WorkHandoffView.swift" "$ROOT/Sources/WorkReviewStore.swift" "$ROOT/Sources/WorkWorkspaceView.swift" "$ROOT/Sources/WorkTaskChat.swift" "$ROOT/Sources/AskWorkPlan.swift" "$ROOT/Sources/MeetingPrep.swift" "$ROOT/Sources/MeetingPrepStore.swift" "$ROOT/Sources/MeetingPrepViews.swift" "$ROOT/Sources/WorkOrchestrator.swift" "$ROOT/Sources/WorkLensPlans.swift" "$ROOT/Sources/WorkLensPlansPump.swift" "$ROOT/Sources/WorkChatQueue.swift" "$ROOT/Sources/WorkReferences.swift" "$ROOT/Sources/WorkTaskContext.swift" "$ROOT/Sources/WorkContextMeter.swift" "$ROOT/Sources/PermissionGuideModel.swift" "$ROOT/Sources/PermissionGuideSystem.swift" "$ROOT/Sources/PermissionFlowVendored.swift" "$ROOT/Sources/PermissionDragFlow.swift" "$ROOT/Sources/PermissionGuideViews.swift" "$ROOT/Sources/ProviderConnectModel.swift" "$ROOT/Sources/ProviderConnectViews.swift" \
  "$ROOT/Tests/Control2FoundationLabApp.swift" -framework SwiftUI -framework AppKit -framework ServiceManagement \
  -o "$APP/Contents/MacOS/COS Control Foundation Lab"
# Share the application's actual brand assets, fonts and supporting resources.
/usr/bin/ditto "$ROOT/Resources" "$APP/Contents/Resources"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$LAB_ID</string>
<key>CFBundleName</key><string>$LAB_NAME</string>
<key>CFBundleDisplayName</key><string>$LAB_NAME</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleExecutable</key><string>COS Control Foundation Lab</string>
<key>CFBundleShortVersionString</key><string>$LAB_VERSION</string>
<key>CFBundleVersion</key><string>$LAB_BUILD</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/bin/xattr -cr "$APP"
/usr/bin/codesign --force --deep --sign - "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"
/usr/bin/ditto -c -k --norsrc --keepParent "$APP" "$OUT/COS-Control-Foundation-Lab.zip"
if [[ "${COS_WORK_SESSION_HUB_BUILD:-0}" == 1 ]]; then
  # The preview launcher starts only the isolated sample shell. No connected launcher ships with this candidate.
  cat > "$OUT/start-work-session-hub.command" <<SH
#!/bin/zsh
set -euo pipefail
HUB_HOME=\$(mktemp -d /tmp/cos-work-session-hub-preview.XXXXXX)
COS_CONTROL_TEST_HOME="\$HUB_HOME" COS_WORK_SESSION_HUB_PREVIEW=1 "$APP/Contents/MacOS/COS Control Foundation Lab"
SH
  chmod +x "$OUT/start-work-session-hub.command"
  (cd "$OUT" && /usr/bin/zip -q -u COS-Control-Foundation-Lab.zip start-work-session-hub.command)
else
cp "$ROOT/scripts/start-foundation-lab.command" "$OUT/start-foundation-lab.command"
cp "$ROOT/scripts/start-work-connected.command" "$OUT/start-work-connected.command"
chmod +x "$OUT/start-foundation-lab.command" "$OUT/start-work-connected.command"
(cd "$OUT" && /usr/bin/zip -q -u COS-Control-Foundation-Lab.zip start-foundation-lab.command start-work-connected.command)
cp "$ROOT/scripts/start-work-preview.command" "$OUT/start-work-preview.command"
cp "$ROOT/scripts/start-work-redesign.command" "$OUT/start-work-redesign.command"
chmod +x "$OUT/start-work-preview.command" "$OUT/start-work-redesign.command"
(cd "$OUT" && /usr/bin/zip -q -u COS-Control-Foundation-Lab.zip start-work-preview.command start-work-redesign.command)
fi
echo "$APP"
