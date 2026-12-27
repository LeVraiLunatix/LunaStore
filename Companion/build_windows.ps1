# Run from a Windows x64 checkout with the Actions artifact in build/LunaStore.ipa.
$ErrorActionPreference = 'Stop'
Push-Location (Split-Path -Parent $PSScriptRoot)
try {
    $ipa = (Resolve-Path 'build/LunaStore.ipa').Path
    $python = 'build/win-python/Scripts/python.exe'
    if (!(Test-Path $python)) {
        python -m venv build/win-python
        if ($LASTEXITCODE) { throw 'Python 3.11 required' }
    }
    & $python -m pip install -q -r Companion/windows/requirements.txt
    if ($LASTEXITCODE) { throw 'Python dependencies' }
    cargo build --manifest-path Companion/windows/Cargo.toml --release --locked
    if ($LASTEXITCODE) { throw 'Rust worker' }
    cargo test --release --locked --lib --features mobile --manifest-path Companion/windows/Cargo.toml
    if ($LASTEXITCODE) { throw 'On-device engine test' }
    $worker = (Resolve-Path 'Companion/windows/target/release/luna-worker.exe').Path
    & $python Companion/windows/test_windows.py -v
    if ($LASTEXITCODE) { throw 'Windows tests' }
    $icon = (Resolve-Path 'Resources/Assets.xcassets/AppIcon.appiconset/Luna.png').Path
    & $python -m PyInstaller --clean --noconfirm --onefile --windowed --name LunaStore-Companion --distpath build/Windows --workpath build/pyinstaller --specpath build/pyinstaller-spec --add-binary "$worker;." --add-data "$ipa;." --add-data "$icon;." --icon $icon Companion/windows_app.py
    if ($LASTEXITCODE) { throw 'Package' }
    $report = Join-Path (Resolve-Path build).Path ("diag-" + [guid]::NewGuid().ToString() + ".json")
    $process = Start-Process -FilePath 'build/Windows/LunaStore-Companion.exe' -ArgumentList '--self-test', ('"' + $report + '"') -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode) { throw 'Executable test' }
    $result = Get-Content -Raw -LiteralPath $report | ConvertFrom-Json
    if ($result.ipa -ne (Get-FileHash $ipa).Hash -or !$result.qr -or !$result.dpapi) { throw 'Invalid package' }
    & $python Companion/windows/notices.py
    if ($LASTEXITCODE) { throw 'Dependency notices' }
    # The Rust-only window. Built last: it reuses the worker's file name in target/release.
    cargo test --release --locked --features gui --manifest-path Companion/windows/Cargo.toml
    if ($LASTEXITCODE) { throw 'Window tests' }
    cargo build --release --locked --features gui --manifest-path Companion/windows/Cargo.toml
    if ($LASTEXITCODE) { throw 'Window build' }
    Copy-Item -LiteralPath $worker -Destination 'build/Windows/LunaStore.exe'
    Copy-Item -LiteralPath 'Docs/Windows.md' -Destination 'build/Windows/Lisez-moi.md'
    Copy-Item -LiteralPath $ipa -Destination 'build/Windows/LunaStore.ipa'
    $result
    Get-FileHash build/Windows/LunaStore-Companion.exe | Format-List
} finally {
    Pop-Location
}
