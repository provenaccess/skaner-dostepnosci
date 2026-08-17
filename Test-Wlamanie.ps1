<#
    Test-Wlamanie.ps1

    Sprawdza, czy strona nosi slady wstrzyknietego spamu hazardowego.

    Po co: skan wykryl kilka witryn restauracyjnych z setkami ukrytych linkow
    do indonezyjskich stron hazardowych. To nie sa strony z problemem
    dostepnosci, tylko strony po wlamaniu. Trzeba je wykluczyc ze statystyk,
    a wlascicieli powiadomic.

    ZASADA: powiadamiamy dopiero po potwierdzeniu. Powiedzenie komus
    "masz wlamanie", gdy go nie ma, jest gorsze niz milczenie.

    Kryterium: co najmniej dwa niezalezne sygnaly. Jeden moze byc przypadkiem -
    slowo "slot" wystepuje w angielskim ("time slot"), a link do pliku .apk
    moze byc legalna aplikacja restauracji.

    Uzycie:
        .\Test-Wlamanie.ps1 -Domeny a.com,b.com
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string[]]$Domeny,
    [int]$TimeoutSec = 20
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0 Safari/537.36"

# Kazdy sygnal osobno. Nazwa opisuje, co konkretnie wskazuje na wlamanie.
$Sygnaly = @(
    @{ nazwa = "slownictwo hazardu indonezyjskiego"; wzor = '(?i)\b(gacor|maxwin|togel|judi|situs|bandar|pragmatic play|rtp live)\b' }
    @{ nazwa = "link do pliku .apk";                 wzor = '(?i)href\s*=\s*["'']?[^"''>\s]+\.apk' }
    @{ nazwa = "przycisk pobierania apk";            wzor = '(?i)download-apk|apk-depot|daftar\b' }
    @{ nazwa = "masowe linki na obce domeny .id";    wzor = '(?i)href\s*=\s*["'']?https?://[^"''>\s]*\.id[/"'']' }
    @{ nazwa = "ukryty blok linkow";                 wzor = '(?i)style\s*=\s*["''][^"'']*(display\s*:\s*none|position\s*:\s*absolute\s*;\s*left\s*:\s*-\d{4})' }
    @{ nazwa = "slowo slot w linku";                 wzor = '(?i)href\s*=\s*["'']?https?://[^"''>\s]*slot' }
)

function Pobierz {
    param([string]$Domena)
    foreach ($proto in @("https","http")) {
        try {
            return (Invoke-WebRequest -Uri "$proto`://$Domena" -UseBasicParsing `
                    -TimeoutSec $TimeoutSec -UserAgent $UA -MaximumRedirection 5 -ErrorAction Stop).Content
        } catch { }
    }
    return $null
}

Write-Host ""
foreach ($d in $Domeny) {
    Write-Host ("--- {0} ---" -f $d) -ForegroundColor White
    $html = Pobierz $d
    if (-not $html) { Write-Host "  BRAK ODPOWIEDZI" -ForegroundColor DarkGray; Write-Host ""; continue }

    $trafione = New-Object System.Collections.Generic.List[string]
    foreach ($s in $Sygnaly) {
        $m = [regex]::Matches($html, $s.wzor)
        if ($m.Count -gt 0) { $trafione.Add(("{0} ({1}x)" -f $s.nazwa, $m.Count)) }
    }

    if ($trafione.Count -ge 2) {
        Write-Host ("  WLAMANIE POTWIERDZONE - {0} sygnalow" -f $trafione.Count) -ForegroundColor Red
    } elseif ($trafione.Count -eq 1) {
        Write-Host "  NIEPEWNE - tylko jeden sygnal, moze byc przypadek" -ForegroundColor Yellow
    } else {
        Write-Host "  CZYSTA - brak sladow" -ForegroundColor Green
    }
    foreach ($t in $trafione) { Write-Host ("    {0}" -f $t) -ForegroundColor DarkGray }
    Write-Host ""
    Start-Sleep -Milliseconds 700
}
