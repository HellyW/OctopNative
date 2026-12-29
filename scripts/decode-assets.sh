#!/bin/sh
# Decode base64 assets (pushed as text) back to binary before building.
set -eu
base64 -d "App/Assets.xcassets/AppIcon.appiconset/icon-1024.png.b64" > "App/Assets.xcassets/AppIcon.appiconset/icon-1024.png" 2>/dev/null || base64 -D -i "App/Assets.xcassets/AppIcon.appiconset/icon-1024.png.b64" -o "App/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
base64 -d "App/Assets.xcassets/LaunchMascot.imageset/mascot.png.b64" > "App/Assets.xcassets/LaunchMascot.imageset/mascot.png" 2>/dev/null || base64 -D -i "App/Assets.xcassets/LaunchMascot.imageset/mascot.png.b64" -o "App/Assets.xcassets/LaunchMascot.imageset/mascot.png"
base64 -d "App/Assets.xcassets/LaunchWordmark.imageset/wordmark-dark.png.b64" > "App/Assets.xcassets/LaunchWordmark.imageset/wordmark-dark.png" 2>/dev/null || base64 -D -i "App/Assets.xcassets/LaunchWordmark.imageset/wordmark-dark.png.b64" -o "App/Assets.xcassets/LaunchWordmark.imageset/wordmark-dark.png"
base64 -d "App/Assets.xcassets/LaunchWordmark.imageset/wordmark.png.b64" > "App/Assets.xcassets/LaunchWordmark.imageset/wordmark.png" 2>/dev/null || base64 -D -i "App/Assets.xcassets/LaunchWordmark.imageset/wordmark.png.b64" -o "App/Assets.xcassets/LaunchWordmark.imageset/wordmark.png"
base64 -d "App/Resources/Avatar/octopus-done.mp4.b64" > "App/Resources/Avatar/octopus-done.mp4" 2>/dev/null || base64 -D -i "App/Resources/Avatar/octopus-done.mp4.b64" -o "App/Resources/Avatar/octopus-done.mp4"
base64 -d "App/Resources/Avatar/octopus-error.mp4.b64" > "App/Resources/Avatar/octopus-error.mp4" 2>/dev/null || base64 -D -i "App/Resources/Avatar/octopus-error.mp4.b64" -o "App/Resources/Avatar/octopus-error.mp4"
base64 -d "App/Resources/Avatar/octopus-executing.mp4.b64" > "App/Resources/Avatar/octopus-executing.mp4" 2>/dev/null || base64 -D -i "App/Resources/Avatar/octopus-executing.mp4.b64" -o "App/Resources/Avatar/octopus-executing.mp4"
base64 -d "App/Resources/Avatar/octopus-idle.mp4.b64" > "App/Resources/Avatar/octopus-idle.mp4" 2>/dev/null || base64 -D -i "App/Resources/Avatar/octopus-idle.mp4.b64" -o "App/Resources/Avatar/octopus-idle.mp4"
base64 -d "App/Resources/Avatar/octopus-routing.mp4.b64" > "App/Resources/Avatar/octopus-routing.mp4" 2>/dev/null || base64 -D -i "App/Resources/Avatar/octopus-routing.mp4.b64" -o "App/Resources/Avatar/octopus-routing.mp4"
base64 -d "App/Resources/Avatar/octopus-waiting.mp4.b64" > "App/Resources/Avatar/octopus-waiting.mp4" 2>/dev/null || base64 -D -i "App/Resources/Avatar/octopus-waiting.mp4.b64" -o "App/Resources/Avatar/octopus-waiting.mp4"
