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

Place the four verified data files in stage/geo. For the exact snapshot, extract just the geo directory from the [portable release](https://github.com/WYJ0904/sub.thewyj.uk/releases/tag/v1.0.0) and verify the hashes in [the data manifest](GEO_DATA_PROVENANCE.md). Rolling datasets may have changed. Keep attribution with the files.

```powershell
Compress-Archive -Path stage\* -DestinationPath dist\Meridian-1.0.0-windows-x64-portable.zip
ISCC.exe "/DStageDir=$PWD\stage" "/DOutputDir=$PWD\dist" windows\packaging\meridian_setup.iss
```

The installer and portable build are unsigned. Build paths, VCS metadata, timestamps and archivers can change binary hashes. Use the published checksums for the official downloads.
