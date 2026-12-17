# Windows PowerShell 5.1 - run only one instance at a time.
$Source = "$env:USERPROFILE\Downloads\adb"
$Destination = '/storage/emulated/0/adb'
$Adb = 'adb.exe'
$ReserveMB = 1024
$BatchSize = 100
$MaxBatchMB = 2048
$CheckEveryMB = 1024
$RetryDelay = 5

$ErrorActionPreference = 'Continue'
$Source = (Get-Item -LiteralPath $Source -ErrorAction Stop).FullName.TrimEnd('\')
$StageName = '.adb-move-6d145c2a'
$Root = "$Destination/$StageName"
$Reserve = [long]$ReserveMB * 1MB
Get-Command $Adb -ErrorAction Stop | Out-Null
$Serial = & $Adb get-serialno
if ($LASTEXITCODE -ne 0 -or -not $Serial -or $Serial -eq 'unknown') {
    throw 'Connect and authorize exactly one Android device first.'
}

# This directory is reserved for temporary transfers by this script.
# Remove abandoned batches from interrupted runs, never final files.
$Init = @'
test ! -L "$root" || exit 17
mkdir -p "$root" || exit 1
if [ ! -f "$root/.owner" ]; then
    contents=$(ls -A "$root") || exit 1
    [ -z "$contents" ] || exit 17
    touch "$root/.owner" || exit 1
fi
rm -rf "$root"/batch-*
'@
$Init = ("root='$Root'`n$Init") -replace "`r`n", "`n"
$B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Init))
while ($true) {
    & $Adb -s $Serial shell -T "echo $B64 | base64 -d | sh"
    if ($LASTEXITCODE -eq 0) {
        break
    }
    if ($LASTEXITCODE -eq 17) {
        throw "Staging directory is not owned by this script: $Root"
    }
    Write-Warning 'Waiting for the phone / staging directory.'
    Start-Sleep -Seconds $RetryDelay
}

# All filenames are passed in an encoded shell command, not interpolated
# into the shell program itself. The file contents are never encoded.
$Remote = @'
if [ "$mode" = prepare ]; then
    mkdir -p "$folder" || exit 1
    mkdir "$stage" || exit 1
fi
cd "$folder" || exit 1
flush=0
while [ "$#" -gt 0 ]; do
    id=$1; size=$2; name=$3; shift 3
    dst="./$name"
    src="$stage/$name"
    if [ "$mode" = prepare ]; then
        if [ -L "$dst" ]; then
            echo "CONFLICT $id"
        elif [ -f "$dst" ]; then
            if ! actual=$(stat -c %s "$dst"); then
                echo "RETRY $id"
            elif [ "$actual" != "$size" ]; then
                echo "CONFLICT $id"
            elif hash=$(sha256sum < "$dst"); then
                echo "HASH $id ${hash%% *}"
                flush=1
            else
                echo "RETRY $id"
            fi
        elif [ -e "$dst" ]; then
            echo "CONFLICT $id"
        else
            echo "SEND $id"
        fi
    elif [ ! -e "$dst" ] && [ ! -L "$dst" ] &&
         [ -f "$src" ] && [ ! -L "$src" ] &&
         actual=$(stat -c %s "$src") && [ "$actual" = "$size" ] &&
         mv -nT "$src" "$dst" && [ ! -e "$src" ] &&
         [ -f "$dst" ] && [ ! -L "$dst" ]; then
        echo "OK $id"
        flush=1
    fi
done
if [ "$mode" = finish ]; then
    rm -rf "$stage" || exit 1
fi
if [ "$flush" -eq 1 ]; then sync || exit 1; fi
echo DONE
'@

$RetrySingle = New-Object 'System.Collections.Generic.HashSet[string]'
$Conflicts = New-Object 'System.Collections.Generic.HashSet[string]'
$Free = [long]0
$SinceCheck = [long]0
$Refresh = $true
$Moved = 0
$Full = $false

:Transfer do {
    $Retry = $false
    $Groups = Get-ChildItem -LiteralPath $Source -File -Recurse -Force -ErrorAction Stop |
        Where-Object {
            -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
            -not $Conflicts.Contains($_.FullName) -and
            -not ($_.FullName.Substring($Source.Length + 1) -like "$StageName\*") -and
            $_.FullName -ne "$Source\$StageName"
        } | Group-Object DirectoryName -CaseSensitive

    foreach ($Group in $Groups) {
        $Folder = $Destination + $Group.Name.Substring($Source.Length).Replace('\', '/')
        $F = "'" + $Folder.Replace("'", "'\''") + "'"
        $Files = @($Group.Group)
        $Index = 0

        while ($Index -lt $Files.Count) {
            # Cached storage, refreshed on errors and near capacity.
            $FirstCost = [long]$Files[$Index].Length + 8192
            if ($Refresh -or $SinceCheck -ge ($CheckEveryMB * 1MB) -or
                $Free -lt ($Reserve + $FirstCost + 64MB)) {
                while ($true) {
                    $DF = & $Adb -s $Serial shell -T "df -k '$Destination'"
                    $Code = $LASTEXITCODE
                    $Cols = ("$($DF | Select-Object -Last 1)").Trim() -split '\s+'
                    if ($Code -eq 0 -and $Cols.Count -ge 4 -and $Cols[3] -match '^\d+$') {
                        $Free = [long]$Cols[3] * 1024
                        $SinceCheck = 0
                        $Refresh = $false
                        break
                    }
                    Write-Warning 'Waiting for storage / device.'
                    Start-Sleep -Seconds $RetryDelay
                }
            }

            $Batch = @()
            $Bytes = [long]0
            $ArgBytes = 0
            while ($Index -lt $Files.Count -and $Batch.Count -lt $BatchSize) {
                $File = $Files[$Index]
                $File.Refresh()
                if (-not $File.Exists) {
                    $Index++; continue
                }
                $Cost = [long]([math]::Ceiling($File.Length / 4096) * 4096) + 4096
                $ArgCost = [Text.Encoding]::UTF8.GetByteCount($File.FullName + $File.Name) + 100
                if ($Batch.Count -gt 0 -and (
                        $RetrySingle.Contains($File.FullName) -or
                        $RetrySingle.Contains($Batch[0].Path) -or
                        $Bytes + $Cost -gt ($Free - $Reserve) -or
                        $Bytes + $Cost -gt ($MaxBatchMB * 1MB) -or
                        $ArgBytes + $ArgCost -gt 10000 -or
                        $Batch.Name -contains $File.Name)) {
                    break
                }
                $Batch += [pscustomobject]@{
                    Path = $File.FullName; Name = $File.Name
                    Length = $File.Length; Modified = $File.LastWriteTimeUtc; Cost = $Cost
                }
                $Bytes += $Cost
                $ArgBytes += $ArgCost
                $Index++
            }
            if ($Batch.Count -eq 0) {
                continue
            }

            $Stage = "$Root/batch-$([guid]::NewGuid().ToString('N'))"
            $Manifest = @(for ($i = 0; $i -lt $Batch.Count; $i++) {
                    $N = "'" + $Batch[$i].Name.Replace("'", "'\''") + "'"
                    "$i $($Batch[$i].Length) $N"
                }) -join ' '
            $Header = "folder=$F; stage='$Stage'; set -- $Manifest"
            $Script = ("mode=prepare`n$Header`n$Remote") -replace "`r`n", "`n"
            $B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Script))
            $Prepared = @(& $Adb -s $Serial shell -T "echo $B64 | base64 -d | sh")
            $PrepareOK = $LASTEXITCODE -eq 0 -and $Prepared -contains 'DONE'
            $Paths = @()
            $SentCost = [long]0
            $Result = @()
            $FinishOK = $false
            $NoSpace = $false

            if ($PrepareOK) {
                for ($i = 0; $i -lt $Batch.Count; $i++) {
                    if ($Prepared -contains "SEND $i") {
                        if ($SentCost + $Batch[$i].Cost -gt ($Free - $Reserve)) {
                            $NoSpace = $true
                            break
                        }
                        $Paths += $Batch[$i].Path
                        $SentCost += $Batch[$i].Cost
                    }
                }
                if ($Paths.Count -gt 0) {
                    Write-Host "Transferring $($Paths.Count) file(s)..."
                    & $Adb -s $Serial push -Z @Paths "$Stage/"
                    if ($LASTEXITCODE -eq 0) {
                        $Script = ("mode=finish`n$Header`n$Remote") -replace "`r`n", "`n"
                        $B64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Script))
                        $Result = @(& $Adb -s $Serial shell -T "echo $B64 | base64 -d | sh")
                        $FinishOK = $LASTEXITCODE -eq 0 -and $Result -contains 'DONE'
                    }
                }
            }

            if ($FinishOK) {
                $Free -= $SentCost
                $SinceCheck += $SentCost
            } else {
                # Retry cleanup until reachable. Ctrl+C remains safe here.
                while ($true) {
                    & $Adb -s $Serial shell -T "rm -rf '$Stage'"
                    if ($LASTEXITCODE -eq 0) {
                        break
                    }
                    Start-Sleep -Seconds $RetryDelay
                }
                if (-not $PrepareOK -or $Paths.Count -gt 0) {
                    $Refresh = $true
                }
            }

            for ($i = 0; $i -lt $Batch.Count; $i++) {
                $Entry = $Batch[$i]
                $OK = $FinishOK -and ($Paths -ccontains $Entry.Path) -and ($Result -contains "OK $i")
                if ($PrepareOK -and $Prepared -contains "CONFLICT $i") {
                    [void]$Conflicts.Add($Entry.Path)
                    Write-Warning "Destination conflict: $($Entry.Path)"
                    continue
                }
                try {
                    if ($PrepareOK -and -not $OK) {
                        $HashLine = $Prepared | Where-Object { $_ -match "^HASH $i [a-fA-F0-9]{64}$" } | Select-Object -First 1
                        if ($HashLine) {
                            $LocalHash = (Get-FileHash -LiteralPath $Entry.Path -Algorithm SHA256 -ErrorAction Stop).Hash
                            if ($LocalHash -ne ($HashLine -split ' ')[2]) {
                                [void]$Conflicts.Add($Entry.Path)
                                Write-Warning "Different destination file: $($Entry.Path)"
                                continue
                            }
                            $OK = $true
                        }
                    }
                    if ($OK) {
                        $Current = Get-Item -LiteralPath $Entry.Path -Force -ErrorAction Stop
                        if ($Current.Length -ne $Entry.Length -or $Current.LastWriteTimeUtc -ne $Entry.Modified) {
                            throw 'Source changed; keeping the PC file.'
                        }
                        Remove-Item -LiteralPath $Entry.Path -Force -ErrorAction Stop
                        [void]$RetrySingle.Remove($Entry.Path)
                        $Moved++
                        continue
                    }
                } catch {
                    Write-Warning "$($Entry.Path): $_"
                }
                [void]$RetrySingle.Add($Entry.Path)
                $Retry = $true
                $Refresh = $true
                Write-Warning "Will retry: $($Entry.Path)"
            }
            if ($NoSpace) {
                $Full = $true
                break Transfer
            }
        }
    }
    if ($Retry) {
        Write-Host "Retrying remaining files in $RetryDelay seconds..."
        Start-Sleep -Seconds $RetryDelay
    }
} while ($Retry)

if ($Full) {
    Write-Warning 'Insufficient storage. Remaining originals retained.'
}
Write-Host "Moved: $Moved. Destination conflicts: $($Conflicts.Count)."

# Scan files
adb shell content call --uri content://media/ --method scan_volume --arg external_primary
