<#
    Wyczysc-Adresy.ps1

    Usuwa z zebranych danych adresy e-mail wygladajace na imienne.

    Po co: adres ogolny firmy (info@, contact@) nie jest danymi osobowymi.
    Adres imienny (adrienne@, anamariasalbego@) juz jest - to konkretna osoba
    fizyczna. Nota o prywatnosci deklaruje, ze zbieramy wylacznie adresy ogolne,
    wiec dane musza to odzwierciedlac. 7 sierpnia 2026 kontrola wykazala 204
    takie adresy na 1118 zebranych, czyli 18%.

    ZASADA: przy watpliwosci usuwamy. Utrata kilkudziesieciu prawdziwych
    adresow firmowych kosztuje mniej niz przechowywanie danych osobowych,
    ktorych nie potrzebujemy. Wynik badania sie nie zmienia - kasujemy tylko
    kolumne z kontaktem, nie rekord.

    Uzycie:
        .\Wyczysc-Adresy.ps1 -InputFile raport-toronto.csv -TylkoPodglad
        .\Wyczysc-Adresy.ps1 -InputFile raport-toronto.csv
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InputFile,
    [switch]$TylkoPodglad
)

$ErrorActionPreference = "Stop"
if (-not (Test-Path $InputFile)) { throw "Nie znaleziono pliku: $InputFile" }
$InputFile = (Resolve-Path $InputFile).ProviderPath

# Adresy funkcyjne - te zostaja. Lista celowo szeroka.
$Funkcyjne = '^(info|contact|office|hello|mail|e?mail|kontakt|support|sales|admin|' +
             'reservations?|orders?|catering|events?|booking(s)?|enquir(y|ies)|inquir(y|ies)|' +
             'team|hi|hey|eat|food|general|manager|management|marketing|help|' +
             'customerservice|service|hr|jobs|careers|press|media|accounts?|billing|' +
             'webmaster|postmaster|feedback|delivery|takeout|shop|store|front(desk)?|' +
             'welcome|ask|guest|guests|host|hosting|reception|frontofhouse|' +
             'accessibility|privacy|legal|abuse|security|noreply|no-reply|donotreply)$'

# Slowa wskazujace, ze lokalny czlon opisuje lokal, nie osobe.
$Biznesowe = 'cafe|bar|pub|grill|kitchen|pizza|sushi|thai|deli|bistro|resto|restaurant|' +
             'house|room|club|lounge|bakery|coffee|tea|wine|beer|brew|farm|fish|meat|' +
             'taco|burger|noodle|ramen|curry|steak|diner|eatery|juice|' +
             'chicken|bbq|pasta|pizzeria|tavern|market|shop|store|kebab|shawarma|ramen'

function CzyImienny {
    param([string]$Adres, [string]$Domena)

    if (-not $Adres) { return $false }
    $lokalny = (($Adres -split '@')[0]).ToLower().Trim()
    if (-not $lokalny) { return $false }

    if ($lokalny -match $Funkcyjne) { return $false }
    if ($lokalny -match $Biznesowe) { return $false }

    # UWAGA - tu byl blad. Wczesniej cyfra w czlonie lokalnym byla traktowana
    # jak dowod, ze to nie imie, i przez to zostal w bazie adres
    # "imienazwisko12@przyklad.com" - imie i nazwisko z koncowka. Cyfry
    # usuwamy PRZED sprawdzeniem, zamiast na nich polegac.
    $bezCyfr = $lokalny -replace '\d',''
    if ($bezCyfr.Length -lt 3) { return $false }

    # Najmocniejszy sygnal: czy czlon lokalny wiaze sie z nazwa domeny.
    # "nazwafirmy@nazwafirmy.com" opisuje firme.
    # "imiedrugieimie@przyklad.com" opisuje czlowieka.
    # Pierwsza wersja tego skryptu tego nie sprawdzala i zostawila w bazie
    # pelne imiona i nazwiska, bo lapala tylko czlony dlugosci 3-12 znakow.
    # Przy darmowej poczcie (gmail, yahoo) nazwa domeny nic nie mowi o firmie,
    # wiec ten test pomijamy i zostaje samo dopasowanie do slow branzowych.
    $darmowa = $Domena -match '(?i)(gmail|yahoo|hotmail|outlook|live|icloud|aol|gmx|wp\.pl|o2\.pl|onet)\.'
    if ($Domena -and -not $darmowa) {
        $rdzen     = ((($Domena -split '\.')[0]).ToLower() -replace '[^a-z0-9]','')
        $lokCzysty = ($bezCyfr -replace '[^a-z]','')
        if ($rdzen.Length -ge 4 -and $lokCzysty.Length -ge 3) {
            if ($rdzen.Contains($lokCzysty) -or $lokCzysty.Contains($rdzen)) { return $false }
            $wspolny = 0
            $max = [math]::Min($rdzen.Length, $lokCzysty.Length)
            for ($i = 0; $i -lt $max; $i++) {
                if ($rdzen[$i] -eq $lokCzysty[$i]) { $wspolny++ } else { break }
            }
            if ($wspolny -ge 5) { return $false }
        }
    }

    # Zostalo: czlon niepowiazany z domena i bez slowa branzowego.
    # Traktujemy jak adres osoby.
    if ($bezCyfr -match '^[a-z][a-z._+-]{2,}$') { return $true }
    return $false
}

$dane = @(Import-Csv $InputFile -Encoding UTF8)
$doUsuniecia = @($dane | Where-Object { CzyImienny -Adres $_.Email -Domena $_.Domena })

Write-Host ""
Write-Host ("Plik: {0}" -f (Split-Path $InputFile -Leaf)) -ForegroundColor Cyan
Write-Host ("Rekordow: {0}, z adresem: {1}" -f $dane.Count, @($dane | Where-Object { $_.Email }).Count)
Write-Host ("Do usuniecia jako imienne: {0}" -f $doUsuniecia.Count) -ForegroundColor Yellow
Write-Host ""

if ($doUsuniecia.Count -gt 0) {
    Write-Host "Probka:" -ForegroundColor DarkGray
    $doUsuniecia | Select-Object -First 12 | ForEach-Object {
        Write-Host ("  {0,-34} {1}@..." -f $_.Domena, (($_.Email -split '@')[0]))
    }
    Write-Host ""
}

if ($TylkoPodglad) {
    Write-Host "Tryb podgladu - nic nie zmieniono." -ForegroundColor DarkGray
    Write-Host ""
    return
}

if ($doUsuniecia.Count -eq 0) {
    Write-Host "Nic do zrobienia." -ForegroundColor Green
    Write-Host ""
    return
}

# Kopia przed zmiana - nauczone na wlasnej szkodzie.
$kopia = "$InputFile.przed-czyszczeniem.bak"
if (-not (Test-Path $kopia)) { Copy-Item $InputFile $kopia -Force }

foreach ($w in $dane) {
    if (CzyImienny -Adres $w.Email -Domena $w.Domena) { $w.Email = "" }
}
$dane | Export-Csv -Path $InputFile -NoTypeInformation -Encoding UTF8

Write-Host ("Usunieto {0} adresow. Rekordy zostaly - skasowano tylko kolumne kontaktu." -f $doUsuniecia.Count) -ForegroundColor Green
Write-Host ("Kopia przed zmiana: {0}" -f (Split-Path $kopia -Leaf)) -ForegroundColor DarkGray
Write-Host ""
