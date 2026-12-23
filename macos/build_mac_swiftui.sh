#!/usr/bin/env bash
set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$(dirname "$SRC_DIR")"
APP_BUNDLE="$OUT_DIR/百题斩.app"
if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ]; then
  SDK_PATH="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
else
  SDK_PATH="$(xcrun --show-sdk-path)"
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "[1/4] Compiling pure native SwiftUI macOS app (Vision OCR + LocalControlServer)..."
swiftc -O -parse-as-library -DBLANK_EDITION \
  -sdk "$SDK_PATH" \
  "$SRC_DIR/Models.swift" \
  "$SRC_DIR/CloudDriveSync.swift" \
  "$SRC_DIR/MathTextView.swift" \
  "$SRC_DIR/LocalControlServer.swift" \
  "$SRC_DIR/SlashView.swift" \
  "$SRC_DIR/DiagnosisDashboardView.swift" \
  "$SRC_DIR/BankImportView.swift" \
  "$SRC_DIR/SecondaryViews.swift" \
  "$SRC_DIR/ExamModeView.swift" \
  "$SRC_DIR/AIExamApp.swift" \
  -framework SwiftUI -framework AppKit -framework Foundation -framework PDFKit -framework Vision -framework Network \
  -o "$APP_BUNDLE/Contents/MacOS/AIExamSlashBlank"

echo "[2/4] Bundling AI Skill & AppIcon..."
cp "$SRC_DIR/ai_diagnosis_skill.md" "$APP_BUNDLE/Contents/Resources/ai_diagnosis_skill.md"
cp "$SRC_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$SRC_DIR/AppIcon_1024.png" "$APP_BUNDLE/Contents/Resources/AppIcon.png"

echo "[3/4] Writing Info.plist..."
cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>百题斩</string>
    <key>CFBundleDisplayName</key>
    <string>百题斩</string>
    <key>CFBundleIdentifier</key>
    <string>com.aiexam.review.mac.blank</string>
    <key>CFBundleVersion</key>
    <string>4.3</string>
    <key>CFBundleShortVersionString</key>
    <string>4.3</string>
    <key>CFBundleExecutable</key>
    <string>AIExamSlashBlank</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

echo "[4/4] Ad-hoc signing app bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

file "$APP_BUNDLE/Contents/MacOS/AIExamSlashBlank"
ls -lh "$APP_BUNDLE/Contents/MacOS/AIExamSlashBlank"
echo "NATIVE SWIFTUI MAC APP BUILD SUCCESSFUL: $APP_BUNDLE"
