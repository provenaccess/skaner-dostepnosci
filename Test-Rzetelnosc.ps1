<#
    Test-Rzetelnosc.ps1

    Sprawdza, czy wynikom skanera mozna ufac na tyle, zeby je opublikowac
    i sprzedac.

    ZASADA: ten skrypt NIE korzysta z kodu skanera. Sprawdzanie wlasnej pracy
    tym samym kodem nic nie dowodzi - blad powiela sie i sam siebie potwierdza.
    Logika jest napisana od nowa, innymi wzorcami i w innej kolejnosci.

    Bada trzy rzeczy, kazda odpowiada na inne pytanie:

    1. FALSZYWE ALARMY   - czy strony oznaczone jako wadliwe naprawde takie sa
    2. FALSZYWE PRZEOCZENIA - czy strony oznaczone jako czyste naprawde sa czyste
                              (tego nie sprawdzalem wcale, a zanizona liczba
                               jest tak samo nierzetelna jak zawyzona)
    3. BRAK ODPOWIEDZI   - czy to martwe domeny, blokada, czy blad w danych OSM

    Wynik nie jest werdyktem. Jest materialem do obejrzenia ludzkim okiem -
    dlatego wypisuje pelne fragmenty kodu, a nie tylko liczby.

    Uzycie:
        .\Test-Rzetelnosc.ps1 -InputFile raport-chicago.csv -Ile 15
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InputFile,
    [int]$Ile = 15,                 # ile losowych stron z kazdej grupy
    [int]$TimeoutSec = 15,
    [string]$OutputFile = "weryfikacja.md"
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if (-not (Test-Path $InputFile)) { throw "Nie znaleziono pliku: $InputFile" }
$InputFile = (Resolve-Path $InputFile).ProviderPath
if (-not [IO.Path]::IsPathRooted($OutputFile)) {
    $OutputFile = Join-Path (Get-Location).ProviderPath $OutputFile
}

$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0 Safari/537.36"

function Pobierz {
    param([string]$Url)
    try {
        $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec $TimeoutSec `
             -UserAgent $UA -MaximumRedirection 5 -ErrorAction Stop
        return @{ ok = $true; tresc = $r.Content; kod = $r.StatusCode }
    } catch {
        $kod = ""
        if ($_.Exception.Response) { $kod = [int]$_.Exception.Response.StatusCode }
        return @{ ok = $false; tresc = ""; kod = $kod; blad = $_.Exception.Message }
    }
}

# --- druga, niezalezna implementacja wykrywania ---
# Inne podejscie: zamiast dopasowywac znaczniki <img> jako calosc i sprawdzac
# obecnosc atrybutu, rozbijam zawartosc znacznika na atrybuty i sprawdzam liste.
# Ta sama zasada, inna droga - jesli obie zgadzaja sie co do wyniku, wynik jest
# prawdopodobnie poprawny.

function Znajdz-ObrazyBezOpisu {
    param([string]$Html)
    $wynik = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($Html, '(?is)<img(\s[^>]*)?/?>')) {
        $srodek = $m.Groups[1].Value
        $atrybuty = @()
        foreach ($a in [regex]::Matches($srodek, '(?i)([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*(=\s*("[^"]*"|''[^'']*''|[^\s>]+))?')) {
            $atrybuty += $a.Groups[1].Value.ToLower()
        }
        if ($atrybuty -contains 'alt') { continue }
        # niewidoczne: piksele sledzace i puste podklady
        if ($srodek -match '(?i)(width|height)\s*=\s*["'']?[01]\b') { continue }
        if ($srodek -match '(?i)display\s*:\s*none|visibility\s*:\s*hidden') { continue }
        if ($srodek -match '(?i)facebook\.com/tr|google-analytics|googletagmanager') { continue }
        $wynik.Add(($m.Value -replace '\s+', ' '))
    }
    return $wynik
}

function Znajdz-LinkiBezNazwy {
    param([string]$Html)
    $wynik = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($Html, '(?is)<a(\s[^>]*)?>(.*?)</a>')) {
        $atr = $m.Groups[1].Value
        $srodek = $m.Groups[2].Value
        if ($atr -notmatch '(?i)\bhref\s*=') { continue }
        if ($atr -match '(?i)\baria-label\s*=|\baria-labelledby\s*=|\btitle\s*=') { continue }
        $tekst = ([regex]::Replace($srodek, '(?s)<[^>]*>', '')) -replace '&nbsp;', ' '
        $tekst = ($tekst -replace '\s+', ' ').Trim()
        if ($tekst.Length -gt 0) { continue }
        # obrazek z niepustym opisem nadaje linkowi nazwe
        $maOpis = $false
        foreach ($im in [regex]::Matches($srodek, '(?is)<img[^>]*>')) {
            if ($im.Value -match '(?i)\balt\s*=\s*(["''])([^"'']+)\1') { $maOpis = $true }
        }
        if ($maOpis) { continue }
        $wynik.Add((($m.Value -replace '\s+', ' ')))
    }
    return $wynik
}

function Znajdz-PolaBezEtykiety {
    # Zwraca dwie liczby: pewne braki oraz przypadki sporne (samo placeholder).
    # Placeholder znika po rozpoczeciu pisania, wiec wedlug WCAG 3.3.2 nie jest
    # etykieta - ale czesc narzedzi go akceptuje. Rozdzielam te przypadki, zeby
    # bylo widac, ile wyniku zalezy od tej jednej spornej decyzji.
    param([string]$Html)
    $etykiety = New-Object System.Collections.Generic.HashSet[string]
    foreach ($m in [regex]::Matches($Html, '(?is)<label[^>]*\bfor\s*=\s*(["''])(.*?)\1')) {
        [void]$etykiety.Add($m.Groups[2].Value)
    }
    $pewne = 0; $sporne = 0
    foreach ($m in [regex]::Matches($Html, '(?is)<(input|textarea|select)(\s[^>]*)?/?>')) {
        $t = $m.Value
        if ($t -match '(?i)\btype\s*=\s*["'']?(hidden|submit|button|reset|image|search)\b') { continue }
        if ($t -match '(?i)\baria-label\s*=|\baria-labelledby\s*=|\btitle\s*=') { continue }
        if ($t -match '(?i)\bid\s*=\s*(["''])(.*?)\1' -and $etykiety.Contains($matches[2])) { continue }
        if ($t -match '(?i)\bplaceholder\s*=\s*["''][^"'']+') { $sporne++; continue }
        $pewne++
    }
    return @{ pewne = $pewne; sporne = $sporne }
}

function Znajdz-RamkiBezTytulu {
    param([string]$Html)
    $n = 0
    foreach ($m in [regex]::Matches($Html, '(?is)<iframe(\s[^>]*)?>')) {
        $t = $m.Value
        if ($t -match '(?i)\btitle\s*=') { continue }
        # ukryte ramki analityczne nie sa bariera - uzytkownik nigdy do nich nie dotrze
        if ($t -match '(?i)\b(width|height)\s*=\s*["'']?0\b') { continue }
        if ($t -match '(?i)display\s*:\s*none|visibility\s*:\s*hidden') { continue }
        if ($t -match '(?i)googletagmanager|google-analytics|facebook\.com/tr|hotjar|doubleclick|/ns\.html') { continue }
        if ($t -match '(?i)\baria-hidden\s*=\s*["'']?true') { continue }
        $n++
    }
    return $n
}

function Test-Jezyk {
    param([string]$Html)
    # inne podejscie niz w skanerze: wycinam sam znacznik <html> i badam atrybuty
    $m = [regex]::Match($Html, '(?is)<html(\s[^>]*)?>')
    if (-not $m.Success) { return $false }
    return ($m.Groups[1].Value -match '(?i)\blang\s*=\s*(["''])\s*[a-z]{2}')
}

function Policz-H1 {
    param([string]$Html)
    return ([regex]::Matches($Html, '(?i)<h1[\s>]')).Count
}

# --- dobor probek ---

$dane = @(Import-Csv $InputFile -Encoding UTF8)
$rand = New-Object System.Random(20260806)   # staly zarodek - wynik da sie powtorzyc

$zNaruszeniami = @($dane | Where-Object { $_.Uwagi -eq 'ok' -and [int]$_.Razem -gt 0 })
$czyste        = @($dane | Where-Object { $_.Uwagi -eq 'ok' -and [int]$_.Razem -eq 0 })
$martwe        = @($dane | Where-Object { $_.Uwagi -eq 'brak odpowiedzi' })

function Losuj($tablica, $n) {
    if ($tablica.Count -le $n) { return $tablica }
    return @($tablica | Sort-Object { $rand.Next() } | Select-Object -First $n)
}

$probaA = Losuj $zNaruszeniami $Ile
$probaB = Losuj $czyste ([math]::Min($Ile, 10))
$probaC = Losuj $martwe ([math]::Min($Ile, 10))

$sb = New-Object System.Text.StringBuilder
function W($t) { [void]$sb.AppendLine($t) }

W "# Weryfikacja rzetelnosci skanu"
W ""
W ("Plik: ``{0}``  |  data: {1}" -f (Split-Path $InputFile -Leaf), (Get-Date -Format 'yyyy-MM-dd HH:mm'))
W ""
W ("Populacja: {0} z naruszeniami, {1} czystych, {2} bez odpowiedzi." -f $zNaruszeniami.Count, $czyste.Count, $martwe.Count)
W ""
W "Sprawdzenie wykonano **druga, niezaleznie napisana implementacja** - inne wzorce, inna kolejnosc decyzji. Zgodnosc obu oznacza, ze wynik nie jest artefaktem jednego bledu w kodzie."
W ""

# --- GRUPA A: czy naruszenia sa prawdziwe ---
Write-Host "Sprawdzam strony oznaczone jako wadliwe..." -ForegroundColor Cyan
W "## A. Czy strony oznaczone jako wadliwe naprawde takie sa"
W ""
W "| Domena | Skaner | Obrazy | Linki | Pola | Ramki | lang | H1 | Sporne | Zgodnosc |"
W "|---|---|---|---|---|---|---|---|---|---|"
$zgodneA = 0; $niezgodneA = 0; $spornychLacznie = 0
$przykladyA = New-Object System.Collections.Generic.List[string]
foreach ($w in $probaA) {
    $r = Pobierz "https://$($w.Domena)"
    # Tylko ASCII w plikach .ps1 - PowerShell 5.1 czyta je jako ANSI i wszystko
    # spoza podstawowego zestawu zamienia w smieci, psujac skladnie.
    if (-not $r.ok) { W ("| {0} | {1} | - | - | - | - | - | - | - | nie pobrano |" -f $w.Domena, $w.Razem); continue }
    # Nawiasy @() sa konieczne: PowerShell rozwija liste jednoelementowa do
    # pojedynczej wartosci, wiec $img[0] zwracalo pierwsza LITERE znacznika.
    $img = @(Znajdz-ObrazyBezOpisu $r.tresc)
    $lnk = @(Znajdz-LinkiBezNazwy $r.tresc)
    $pol = Znajdz-PolaBezEtykiety $r.tresc
    $ifr = Znajdz-RamkiBezTytulu $r.tresc
    $lang = Test-Jezyk $r.tresc
    $h1c = Policz-H1 $r.tresc
    $pozostale = $pol.pewne + $ifr + $(if(-not $lang){1}else{0}) + $(if($h1c -eq 0){1}else{0})
    $suma = $img.Count + $lnk.Count + $pozostale
    $spornychLacznie += $pol.sporne
    if ($suma -gt 0) { $zgoda = "TAK"; $zgodneA++ } else { $zgoda = "**NIE**"; $niezgodneA++ }
    W ("| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7} | {8} | {9} |" -f `
        $w.Domena, $w.Razem, $img.Count, $lnk.Count, $pol.pewne, $ifr,
        $(if($lang){"ok"}else{"BRAK"}), $h1c, $pol.sporne, $zgoda)
    if ($img.Count -gt 0 -and $przykladyA.Count -lt 5) {
        $przykladyA.Add(("**{0}** - {1}" -f $w.Domena, $img[0].Substring(0, [Math]::Min(200, $img[0].Length))))
    }
    Start-Sleep -Milliseconds 400
}
W ""
W ("Zgodnych: **{0}**, niezgodnych: **{1}**" -f $zgodneA, $niezgodneA)
W ""
if ($przykladyA.Count) {
    W "Przykladowe znaleziska do obejrzenia okiem:"
    W ""
    foreach ($p in $przykladyA) { W ("- {0}" -f $p) }
    W ""
}

# --- GRUPA B: falszywe przeoczenia ---
Write-Host "Sprawdzam strony oznaczone jako czyste..." -ForegroundColor Cyan
W "## B. Czy strony oznaczone jako czyste naprawde sa czyste"
W ""
W "To jest sprawdzenie, ktorego wczesniej nie zrobilem wcale. Zanizona liczba naruszen jest tak samo nierzetelna jak zawyzona."
W ""
W "| Domena | Skaner | Weryfikator znalazl |"
W "|---|---|---|"
$przeoczenia = 0
foreach ($w in $probaB) {
    $r = Pobierz "https://$($w.Domena)"
    if (-not $r.ok) { W ("| {0} | 0 | nie pobrano |" -f $w.Domena); continue }
    # Nawiasy @() sa konieczne: PowerShell rozwija liste jednoelementowa do
    # pojedynczej wartosci, wiec $img[0] zwracalo pierwsza LITERE znacznika.
    $img = @(Znajdz-ObrazyBezOpisu $r.tresc)
    $lnk = @(Znajdz-LinkiBezNazwy $r.tresc)
    $pol = Znajdz-PolaBezEtykiety $r.tresc
    $ifr = Znajdz-RamkiBezTytulu $r.tresc
    $lang = Test-Jezyk $r.tresc
    $h1c = Policz-H1 $r.tresc
    $pozostale = $pol.pewne + $ifr + $(if(-not $lang){1}else{0}) + $(if($h1c -eq 0){1}else{0})
    $suma = $img.Count + $lnk.Count + $pozostale
    if ($suma -gt 0) { $przeoczenia++ }
    W ("| {0} | 0 | obrazy: {1}, linki: {2}, pola: {3}, ramki: {4}, H1: {5} |" -f `
        $w.Domena, $img.Count, $lnk.Count, $pol.pewne, $ifr, $h1c)
    Start-Sleep -Milliseconds 400
}
W ""
W ("Stron, gdzie weryfikator znalazl cos mimo wyniku zero: **{0}** z {1}" -f $przeoczenia, $probaB.Count)
W ""

# --- GRUPA C: dlaczego brak odpowiedzi ---
Write-Host "Sprawdzam domeny bez odpowiedzi..." -ForegroundColor Cyan
W "## C. Dlaczego czesc domen nie odpowiada"
W ""
W "| Domena | HTTPS | HTTP | DNS | Wniosek |"
W "|---|---|---|---|---|"
foreach ($w in $probaC) {
    $https = Pobierz "https://$($w.Domena)"
    $http  = if ($https.ok) { @{ ok = $true; kod = "-" } } else { Pobierz "http://$($w.Domena)" }
    $dns = try { $null = Resolve-DnsName $w.Domena -Type A -ErrorAction Stop; "jest" } catch { "BRAK" }
    $wniosek = if ($dns -eq "BRAK") { "domena martwa" }
               elseif ($http.ok) { "dziala po HTTP" }
               elseif ($https.kod -eq 403) { "blokuje automaty" }
               else { "niedostepna" }
    W ("| {0} | {1} | {2} | {3} | {4} |" -f $w.Domena, $(if($https.ok){"OK"}else{$https.kod}), $(if($http.ok){"OK"}else{$http.kod}), $dns, $wniosek)
    Start-Sleep -Milliseconds 400
}
W ""
W "## Jak to czytac"
W ""
W "**Grupa A** - kazda niezgodnosc to potencjalny falszywy alarm. Jeden blad w dostawie do klienta kosztuje klienta."
W ""
W "**Grupa B** - kazde znalezisko oznacza, ze skaner przeocza naruszenia, wiec publikowany odsetek jest zanizony. To akurat jest bezpieczniejszy kierunek bledu, ale trzeba go znac i napisac o nim w metodyce."
W ""
W "**Grupa C** - jesli wiekszosc to martwe domeny, mianownik w raporcie trzeba liczyc inaczej: nie 'X% witryn ma naruszenia', tylko 'X% dzialajacych witryn'."

[System.IO.File]::WriteAllText($OutputFile, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))

Write-Host ""
Write-Host "=== WERYFIKACJA ===" -ForegroundColor Green
Write-Host ("Grupa A - zgodnych: {0}, niezgodnych: {1}" -f $zgodneA, $niezgodneA) -ForegroundColor $(if($niezgodneA -eq 0){"Green"}else{"Yellow"})
Write-Host ("Grupa B - przeoczen: {0} z {1}" -f $przeoczenia, $probaB.Count)
Write-Host ""
Write-Host ("Raport: {0}" -f $OutputFile)
