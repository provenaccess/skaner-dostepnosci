<#
    Test-Probki.ps1

    Sprawdza, czy przykladowe rekordy opublikowane na stronie ofertowej
    sa nadal prawdziwe.

    Po co osobny skrypt: te trzy rekordy to jedyny dowod, jaki widzi klient
    zanim zaplaci. Jesli wejdzie na 5411empanadas.com, obejrzy zrodlo strony
    i nie znajdzie tego, co obiecujemy, traci zaufanie do calej reszty - i ma
    racje. Strony sie zmieniaja, wiec to sprawdzenie trzeba powtarzac.

    ZASADA (ta sama co w Test-Rzetelnosc.ps1): ten skrypt nie korzysta z kodu
    skanera. Sprawdzanie wlasnej pracy tym samym kodem niczego nie dowodzi.

    Uzycie:
        .\Test-Probki.ps1
#>

[CmdletBinding()]
param(
    [int]$TimeoutSec = 20
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0 Safari/537.36"

# To, co strona twierdzi publicznie. Zmiana tresci strony wymaga zmiany tutaj.
$Probki = @(
    @{ domena = "5411empanadas.com";              razem = 30; bezAlt = 14; obrazow = 15; typ = "alt" }
    @{ domena = "atavolachi.com";                  razem = 29; bezAlt = 18; obrazow = 24; typ = "alt" }
    @{ domena = "aliceandfriendsvegankitchen.com"; razem = 18; typ = "link" }
)

function Pobierz {
    param([string]$Domena)
    foreach ($proto in @("https","http")) {
        try {
            $r = Invoke-WebRequest -Uri "$proto`://$Domena" -UseBasicParsing `
                 -TimeoutSec $TimeoutSec -UserAgent $UA -MaximumRedirection 5 -ErrorAction Stop
            return $r.Content
        } catch { }
    }
    return $null
}

# Niezalezna implementacja liczenia obrazow bez opisu.
# Napisana od nowa, celowo innym stylem niz w skanerze.
function Policz-Obrazy {
    param([string]$Html)
    $wszystkie = @([regex]::Matches($Html, '(?is)<img\s[^>]*?>'))
    $bez = New-Object System.Collections.Generic.List[string]
    foreach ($t in $wszystkie) {
        $s = $t.Value
        # <img alt> bez znaku rownosci jest poprawne skladniowo i znaczy alt=""
        if ($s -match '(?i)[\s"'']alt(\s|=|>|/)') { continue }
        # piksele sledzace i obrazy o zerowym rozmiarze nie sa trescia
        if ($s -match '(?i)(width|height)\s*=\s*["'']?[01](\D|$)') { continue }
        if ($s -match '(?i)display\s*:\s*none|visibility\s*:\s*hidden') { continue }
        if ($s -match '(?i)facebook\.com/tr|google-analytics|googletagmanager|/pixel|beacon') { continue }
        $bez.Add($s)
    }
    return @{ wszystkie = $wszystkie.Count; bez = $bez.Count; przyklad = $(if ($bez.Count) { $bez[0] } else { "" }) }
}

# Link, ktorego jedyna trescia jest obraz z pustym alt, nie ma dostepnej nazwy.
function Policz-LinkiBezNazwy {
    param([string]$Html)
    $n = 0
    $przyklad = ""
    foreach ($m in [regex]::Matches($Html, '(?is)<a\s[^>]*href[^>]*>(.*?)</a>')) {
        $otwarcie = $m.Value.Substring(0, $m.Value.IndexOf('>') + 1)
        if ($otwarcie -match '(?i)aria-label\s*=\s*["''][^"'']+["'']') { continue }
        if ($otwarcie -match '(?i)title\s*=\s*["''][^"'']+["'']') { continue }
        $srodek = $m.Groups[1].Value
        # tekst po usunieciu wszystkich znacznikow
        $tekst = ($srodek -replace '(?s)<[^>]+>', '').Trim()
        if ($tekst.Length -gt 0) { continue }
        # czy w srodku jest obraz z niepustym alt - wtedy link ma nazwe
        $maOpis = $false
        foreach ($i in [regex]::Matches($srodek, '(?is)<img\s[^>]*?>')) {
            if ($i.Value -match '(?i)alt\s*=\s*["''][^"'']+["'']') { $maOpis = $true }
        }
        if ($maOpis) { continue }
        # link musi cokolwiek zawierac - pusty <a></a> to nie jest ten przypadek
        if ($srodek.Trim().Length -eq 0) { continue }
        $n++
        if (-not $przyklad) { $przyklad = $m.Value.Substring(0, [math]::Min(160, $m.Value.Length)) }
    }
    return @{ ile = $n; przyklad = $przyklad }
}

Write-Host ""
Write-Host "Sprawdzam probki opublikowane na stronie ofertowej" -ForegroundColor Cyan
Write-Host ("Data: {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm')) -ForegroundColor DarkGray
Write-Host ""

$zgodne = 0
$rozbiezne = 0
$brak = 0

foreach ($p in $Probki) {
    Write-Host ("--- {0} ---" -f $p.domena) -ForegroundColor White
    $html = Pobierz $p.domena
    if (-not $html) {
        Write-Host "  BRAK ODPOWIEDZI - nie da sie potwierdzic" -ForegroundColor Red
        $brak++
        Write-Host ""
        continue
    }

    if ($p.typ -eq "alt") {
        $w = Policz-Obrazy $html
        Write-Host ("  strona twierdzi:  {0} obrazow bez alt z {1}" -f $p.bezAlt, $p.obrazow)
        Write-Host ("  liczy niezaleznie: {0} obrazow bez alt z {1}" -f $w.bez, $w.wszystkie)
        # Roznica kilku obrazow jest normalna - strony zmieniaja galerie i banery.
        # Istotne jest, czy naruszenie nadal istnieje i czy skala sie zgadza.
        if ($w.bez -eq 0) {
            Write-Host "  ROZBIEZNOSC: naruszenie zniklo, strone naprawiono" -ForegroundColor Red
            $rozbiezne++
        } elseif ([math]::Abs($w.bez - $p.bezAlt) -le [math]::Max(3, $p.bezAlt * 0.3)) {
            Write-Host "  ZGODNE" -ForegroundColor Green
            Write-Host ("  dowod: {0}" -f $w.przyklad.Substring(0, [math]::Min(110, $w.przyklad.Length))) -ForegroundColor DarkGray
            $zgodne++
        } else {
            Write-Host "  ROZBIEZNOSC: naruszenie istnieje, ale liczba sie zmienila" -ForegroundColor Yellow
            Write-Host ("  dowod: {0}" -f $w.przyklad.Substring(0, [math]::Min(110, $w.przyklad.Length))) -ForegroundColor DarkGray
            $rozbiezne++
        }
    }

    if ($p.typ -eq "link") {
        $w = Policz-LinkiBezNazwy $html
        Write-Host  "  strona twierdzi:  link z logo nie ma dostepnej nazwy"
        Write-Host ("  liczy niezaleznie: {0} linkow bez dostepnej nazwy" -f $w.ile)
        if ($w.ile -gt 0) {
            Write-Host "  ZGODNE" -ForegroundColor Green
            Write-Host ("  dowod: {0}" -f ($w.przyklad -replace '\s+',' ')) -ForegroundColor DarkGray
            $zgodne++
        } else {
            Write-Host "  ROZBIEZNOSC: naruszenie zniklo, strone naprawiono" -ForegroundColor Red
            $rozbiezne++
        }
    }
    Write-Host ""
    Start-Sleep -Milliseconds 800
}

Write-Host "=== WYNIK ===" -ForegroundColor Green
Write-Host ("Zgodnych:    {0}" -f $zgodne)
Write-Host ("Rozbieznych: {0}" -f $rozbiezne) -ForegroundColor $(if ($rozbiezne) { "Yellow" } else { "Gray" })
Write-Host ("Bez odpowiedzi: {0}" -f $brak)
Write-Host ""
if ($rozbiezne -gt 0) {
    Write-Host "Popraw tabele w strona\index.html zanim ktokolwiek ja zobaczy." -ForegroundColor Yellow
}
