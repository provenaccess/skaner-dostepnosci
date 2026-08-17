<#
    Test-Skrajne.ps1

    Sprawdza strony z najwieksza liczba naruszen niezaleznym kodem.

    Po co: strona z setka naruszen jest jednoczesnie najbardziej widoczna
    w raporcie i najbardziej prawdopodobnym miejscem bledu w detektorze.
    Jesli jakas kategoria dominuje w skrajnosciach, to zwykle wada kodu,
    a nie stan swiata.

    ZASADA: nie korzysta z kodu skanera. Liczenie napisane od nowa.

    Uzycie:
        .\Test-Skrajne.ps1 -InputFile raport-chicago.csv -Ile 5
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InputFile,
    [int]$Ile = 5,
    [int]$TimeoutSec = 20
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0 Safari/537.36"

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

# Niezalezne liczenie linkow bez dostepnej nazwy.
# Link ma nazwe, jesli ma tekst, aria-label, title, albo zawiera obraz z alt.
function Policz-Linki {
    param([string]$Html)
    $bez = New-Object System.Collections.Generic.List[string]
    $wszystkie = 0
    foreach ($m in [regex]::Matches($Html, '(?is)<a\s[^>]*href[^>]*>(.*?)</a>')) {
        $wszystkie++
        $otw = $m.Value.Substring(0, $m.Value.IndexOf('>') + 1)
        if ($otw -match '(?i)aria-label\s*=\s*["''][^"'']+["'']') { continue }
        if ($otw -match '(?i)title\s*=\s*["''][^"'']+["'']')      { continue }
        if ($otw -match '(?i)aria-hidden\s*=\s*["'']?true')       { continue }
        $srodek = $m.Groups[1].Value
        if ((($srodek -replace '(?s)<[^>]+>', '').Trim()).Length -gt 0) { continue }
        $maAlt = $false
        foreach ($i in [regex]::Matches($srodek, '(?is)<img\s[^>]*?>')) {
            if ($i.Value -match '(?i)alt\s*=\s*["''][^"'']+["'']') { $maAlt = $true }
        }
        if ($maAlt) { continue }
        # pusty <a></a> bez zadnej zawartosci to nie jest link bez nazwy,
        # tylko kotwica albo pozostalosc po szablonie
        if ($srodek.Trim().Length -eq 0) { continue }
        $bez.Add(($m.Value -replace '\s+',' '))
    }
    return @{ wszystkie = $wszystkie; bez = $bez }
}

$dane = @(Import-Csv $InputFile -Encoding UTF8)
$skrajne = @($dane | Where-Object { $_.Uwagi -eq 'ok' } | Sort-Object { [int]$_.Razem } -Descending | Select-Object -First $Ile)

Write-Host ""
Write-Host "Sprawdzam $Ile stron z najwieksza liczba naruszen" -ForegroundColor Cyan
Write-Host ""

foreach ($w in $skrajne) {
    Write-Host ("--- {0} ---" -f $w.Domena) -ForegroundColor White
    Write-Host ("  skaner: razem {0}, w tym linkow bez nazwy {1}" -f $w.Razem, $w.LinkiBezTekstu)
    $html = Pobierz $w.Domena
    if (-not $html) { Write-Host "  BRAK ODPOWIEDZI" -ForegroundColor Red; Write-Host ""; continue }

    $l = Policz-Linki $html
    Write-Host ("  niezaleznie: {0} linkow bez nazwy z {1} wszystkich" -f $l.bez.Count, $l.wszystkie)

    $roznica = [math]::Abs($l.bez.Count - [int]$w.LinkiBezTekstu)
    if ($roznica -le [math]::Max(3, [int]$w.LinkiBezTekstu * 0.2)) {
        Write-Host "  ZGODNE" -ForegroundColor Green
    } else {
        Write-Host ("  ROZBIEZNOSC o {0}" -f $roznica) -ForegroundColor Yellow
    }

    # Trzy przyklady do obejrzenia okiem - liczba nic nie mowi o tym,
    # czy naruszenie jest prawdziwe.
    $ile = [math]::Min(3, $l.bez.Count)
    for ($i = 0; $i -lt $ile; $i++) {
        $t = $l.bez[$i]
        if ($t.Length -gt 150) { $t = $t.Substring(0,150) + "..." }
        Write-Host ("    {0}" -f $t) -ForegroundColor DarkGray
    }
    Write-Host ""
    Start-Sleep -Milliseconds 700
}
