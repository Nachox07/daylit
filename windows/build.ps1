# Builds Daylit.exe into %LOCALAPPDATA%\Programs\Daylit (needs the .NET 10 SDK; running it needs the .NET 10 Desktop Runtime).
# Plain framework-dependent publish: no single-file or runtime pack, so no NuGet download is needed.
$ErrorActionPreference = 'Stop'
$out = Join-Path $env:LOCALAPPDATA 'Programs\Daylit'
$work = Join-Path ([System.IO.Path]::GetTempPath()) "daylit-$([guid]::NewGuid())"
$stage = Join-Path $work 'publish'

try {
    # Keep the running app and its build folder in place while publishing.
    dotnet publish "$PSScriptRoot\Daylit.csproj" -c Release --artifacts-path (Join-Path $work 'artifacts') -o $stage --nologo -v quiet
    if ($LASTEXITCODE -ne 0) { throw "build failed" }

    foreach ($daylit in (Get-Process Daylit -ErrorAction SilentlyContinue)) {
        if ($daylit.HasExited) { continue }
        $quit = $null
        if ([System.Threading.EventWaitHandle]::TryOpenExisting("Local\Daylit.Quit.$($daylit.Id)", [ref]$quit)) {
            try { [void]$quit.Set() }
            finally { $quit.Dispose() }
        } else {
            Write-Warning 'Quit Daylit from the tray within 10 seconds to let it restore the displays.'
        }

        if ($daylit.WaitForExit(10000)) { continue }
        Write-Warning 'Daylit did not quit within 10 seconds. Forcing it to stop.'
        Stop-Process -InputObject $daylit -Force
        if (!$daylit.WaitForExit(5000)) { throw 'Daylit did not stop. Installation was not changed.' }
    }

    New-Item -ItemType Directory -Path $out -Force | Out-Null
    Get-ChildItem -LiteralPath $stage -Force | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $out -Recurse -Force
    }
    "built $out\Daylit.exe"
} finally {
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
