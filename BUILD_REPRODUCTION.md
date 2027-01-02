# Windows x64 build

Use a short ASCII path, Flutter 3.50.1 with Windows desktop support, Visual Studio C++ desktop tools, the Windows SDK, Go 1.27.5 and Inno Setup 6.7.4. See [the version lock](UPSTREAM_LOCK.md). Run the following in PowerShell at the source root in a fresh checkout. Go and Flutter resolve dependencies from their lock files.

```powershell
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter build windows --release --no-pub
New-Item -ItemType Directory stage,dist
Copy-Item build\windows\x64\runner\Release\* stage -Recurse
$env:CGO_ENABLED='0'
$env:GOARCH='amd64'
Push-Location core
go build -mod=readonly -trimpath -tags with_gvisor -ldflags="-s -w" -o ..\stage\MeridianCore.exe ./cmd/core
Pop-Location
Copy-Item LICENSES stage -Recurse
Copy-Item README.md,THIRD_PARTY_NOTICES.md,GEO_DATA_PROVENANCE.md stage
Copy-Item windows\runner\resources\app_icon.ico stage\meridian.ico
```

Place the four verified data files in stage/geo. For the exact snapshot, extract just the geo directory from the [portable release](https://github.com/WYJ0904/sub.thewyj.uk/releases/tag/v1.5.0) and verify the hashes in [the data manifest](GEO_DATA_PROVENANCE.md). Rolling datasets may have changed. Keep attribution with the files.

```powershell
Compress-Archive -Path stage\* -DestinationPath dist\Meridian-1.5.0-windows-x64-portable.zip
ISCC.exe "/DStageDir=$PWD\stage" "/DOutputDir=$PWD\dist" windows\packaging\meridian_setup.iss
```

The installer and portable build are unsigned. Build paths, VCS metadata, timestamps and archivers can change binary hashes. Use the published checksums for the official downloads.

## Android 1.5.0 (20500)

Use JDK 17 or a compatible Android Studio JDK, Android NDK 28.2.13676358, Go 1.27.5 and the locked Flutter SDK. From core/ run the following command with gomobile and gobind on PATH.

```
gomobile bind -target=android/arm64,android/amd64 -androidapi=24 -tags=with_gvisor -ldflags="-s -w" -trimpath -o core.aar ./mobile
```

Extract jni/<ABI>/libgojni.so from the AAR as android/app/src/main/jniLibs/<ABI>/libclash.so for the selected ABI only. The tracked android/app/libs/clash-core.jar uses the matching library name. The binding patch is documented in tool/build_android_core_x86_64.ps1. Run each row separately from the project root with ORG_GRADLE_PROJECT_targetAbi set to the listed ABI.

| ABI | Build |
| --- | --- |
| arm64-v8a | flutter build apk --release --no-pub --target-platform android-arm64 |
| x86_64 | flutter build apk --release --no-pub --target-platform android-x64 |

Save each APK before the next build. To sign your own build, supply MERIDIAN_KEYSTORE_PATH, MERIDIAN_KEYSTORE_PASSWORD, MERIDIAN_KEY_ALIAS and MERIDIAN_KEY_PASSWORD through the environment. Never commit signing material. A different certificate cannot upgrade an official installation. The release uses the existing validated native bindings. Binary hashes may differ across toolchains and signing identities.
