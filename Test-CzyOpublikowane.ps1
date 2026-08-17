<#
    Test-CzyOpublikowane.ps1

    Sprawdza, czy w sieci stoi aktualna wersja stron.

    Po co: 7 sierpnia 2026 raport zostal poprawiony lokalnie (obnizenie
    naglowka z 82,4% na 69,5% po stwierdzeniu, ze brak naglowka H1 nie jest
    scisle naruszeniem WCAG), ale nie zostal ponownie wgrany. Gotowa juz
    wiadomosc do kuratora newslettera cytowala nowe liczby, a link prowadzil
    do strony ze starymi.

    DLACZEGO NIE POROWNUJEMY SKROTOW: Netlify przetwarza HTML przy wgrywaniu -
    minifikuje i zamienia cudzyslowy w atrybutach. Serwowana tresc nigdy nie
    jest identyczna bajt w bajt z plikiem na dysku, wiec porownanie skrotow
    zawsze pokazuje roznice i niczego nie dowodzi. Pierwsza wersja tego
    skryptu miala wlasnie ten blad.

    Zamiast tego sprawdzamy obecnosc konkretnych znacznikow tresci - fragmentow,
    ktore pojawily sie w najnowszej wersji. Liste trzeba aktualizowac przy
    kazdej istotnej zmianie tresci.

    Uruchamiac ZAWSZE przed wyslaniem komukolwiek adresu strony.

    Uzycie:
        .\Test-CzyOpublikowane.ps1
#>

[CmdletBinding()]
param(
    [string]$Adres = "https://provenaccess.com",
    [int]$TimeoutSec = 20
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Znaczniki najnowszej wersji. Kazdy MUSI wystapic na zywej stronie.
# Przy zmianie tresci dopisac tu nowy, charakterystyczny fragment.
$Znaczniki = @(
    @{ url = "/report.html";  opis = "naglowek 69,5% (po korekcie H1)";      wzor = '69\.5%' }
    @{ url = "/report.html";  opis = "naglowek 66,3% (po korekcie H1)";      wzor = '66\.3%' }
    @{ url = "/report.html";  opis = "wyjasnienie kryterium H1";             wzor = 'WCAG does not require a page to have a heading' }
    @{ url = "/report.html";  opis = "raport z dwoch miast";                 wzor = 'Two cities, two countries' }
    @{ url = "/report.html";  opis = "kolumna Replicated";                   wzor = 'Replicated' }
    @{ url = "/report.html";  opis = "zastrzezenie o platformach";           wzor = 'not a judgement of the platforms themselves' }
    @{ url = "/";             opis = "strona glowna o Ontario";              wzor = 'Ontario has a deadline' }
    # UWAGA: nie sprawdzac 'data-netlify' - Netlify usuwa ten atrybut po
    # przetworzeniu formularza przy wdrozeniu, wiec w serwowanym kodzie go nie ma.
    @{ url = "/";             opis = "formularz kontaktowy";                 wzor = 'name="form-name"|name=.form-name' }
    @{ url = "/privacy.html"; opis = "sekcja o formularzu i Netlify w USA";  wzor = 'processed by <strong>Netlify' }
    @{ url = "/thanks.html";  opis = "strona potwierdzenia";                 wzor = 'Thank you' }
)

# Czego NIE powinno juz byc - slady starych wersji.
$Przeterminowane = @(
    @{ url = "/";            opis = "stara tresc o rynku amerykanskim"; wzor = 'ADA' }
    @{ url = "/report.html"; opis = "stary naglowek 82,4% jako glowny"; wzor = '<b>82\.4%</b>' }
)

Write-Host ""
Write-Host ("Sprawdzam, co stoi pod {0}" -f $Adres) -ForegroundColor Cyan
Write-Host ""

$cache = @{}
function Pobierz {
    param([string]$Sciezka)
    if ($cache.ContainsKey($Sciezka)) { return $cache[$Sciezka] }
    try {
        $t = (Invoke-WebRequest -Uri ($Adres + $Sciezka) -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop).Content
    } catch {
        $t = $null
    }
    $cache[$Sciezka] = $t
    return $t
}

$brakuje = 0
Write-Host "--- co powinno byc ---"
foreach ($z in $Znaczniki) {
    $tresc = Pobierz $z.url
    if ($null -eq $tresc) {
        Write-Host ("  {0,-42} STRONA NIEDOSTEPNA" -f $z.opis) -ForegroundColor Red
        $brakuje++
    } elseif ($tresc -match $z.wzor) {
        Write-Host ("  {0,-42} jest" -f $z.opis) -ForegroundColor Green
    } else {
        Write-Host ("  {0,-42} BRAK" -f $z.opis) -ForegroundColor Yellow
        $brakuje++
    }
}

$zostalo = 0
Write-Host ""
Write-Host "--- czego byc nie powinno ---"
foreach ($z in $Przeterminowane) {
    $tresc = Pobierz $z.url
    if ($null -ne $tresc -and $tresc -match $z.wzor) {
        Write-Host ("  {0,-42} NADAL JEST" -f $z.opis) -ForegroundColor Yellow
        $zostalo++
    } else {
        Write-Host ("  {0,-42} usuniete" -f $z.opis) -ForegroundColor Green
    }
}

Write-Host ""
if ($brakuje -eq 0 -and $zostalo -eq 0) {
    Write-Host "AKTUALNA WERSJA JEST W SIECI. Mozna wysylac adres." -ForegroundColor Green
} else {
    Write-Host ("BRAKUJE: {0}   POZOSTALOSCI STAREJ WERSJI: {1}" -f $brakuje, $zostalo) -ForegroundColor Red
    Write-Host "Wgraj strona.zip ponownie i NIE wysylaj nikomu adresu." -ForegroundColor Red
}
Write-Host ""
