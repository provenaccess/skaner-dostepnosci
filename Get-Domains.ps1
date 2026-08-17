<#
    Get-Domains.ps1

    Pobiera adresy stron firm z OpenStreetMap przez Overpass API i zapisuje
    liste domen gotowa do przepuszczenia przez Find-A11yLeads.ps1.

    Dlaczego OSM: dane sa otwarte (licencja ODbL), API jest darmowe i bez klucza,
    a firmy maja pole "website". Zero kosztow, zero lamania regulaminow, zero
    recznego przepisywania z Map Google.

    Dobor segmentu wynika z danych o pozwach ADA za I kw. 2026:
      - restauracje i gastronomia   32% pozwow
      - moda i odziez               25% pozwow
      - Illinois, Kalifornia, Floryda, Nowy Jork  razem 76% pozwow

    Uzycie:
        .\Get-Domains.ps1 -Miasto chicago -Rodzaj gastronomia
        .\Get-Domains.ps1 -Miasto nowyjork -Rodzaj moda -OutputFile ny-moda.txt

    Duze obszary sa dzielone na mniejsze kwadraty, bo publiczny serwer Overpass
    zrywa polaczenie przy zbyt ciezkim zapytaniu.
#>

[CmdletBinding()]
param(
    [ValidateSet("chicago","losangeles","miami","nowyjork","toronto")]
    [string]$Miasto = "chicago",

    [ValidateSet("gastronomia","moda","hotele","kliniki","wszystko")]
    [string]$Rodzaj = "gastronomia",

    [string]$OutputFile = "",
    [double]$Kafelek = 0.10,     # bok kwadratu w stopniach

    # UWAGA: 35 sekund to nie ostroznosc, tylko warunek dzialania.
    # Publiczny Overpass limituje liczbe zapytan z jednego adresu IP i przy
    # krotszych odstepach zwraca 429 Too Many Requests - co wyglada jak awaria
    # serwera, a jest zwykla blokada. Skracanie tej wartosci psuje caly skrypt.
    [int]$PrzerwaMs = 35000,

    # Szerszy zestaw kategorii. Daje wiecej domen, ale ciezsze zapytanie -
    # przy zajetym serwerze Overpass caly przebieg konczy sie zerem.
    [switch]$Szeroko
)

$ErrorActionPreference = "Stop"

# KRYTYCZNE. Polska lokalizacja zapisuje liczby z przecinkiem dziesietnym, wiec
# wspolrzedna 43.58 staje sie "43,58" i obszar wysylany do Overpassa wyglada tak:
#     43,58,-79,64,43,68,-79,54
# czyli osiem liczb zamiast czterech wspolrzednych. Serwer odrzuca to bledem
# HTTP 400, ktory przez skrypt byl polykany i wygladal jak awaria Overpassa.
# Diagnozowalem to trzykrotnie blednie - obwiniajac wage zapytania, wielkosc
# kwadratu i limit zadan - zanim okazalo sie, ze winny jest przecinek.
[System.Threading.Thread]::CurrentThread.CurrentCulture =
    [System.Globalization.CultureInfo]::InvariantCulture

# poludnie, zachod, polnoc, wschod
$Obszary = @{
    "chicago"    = @(41.64, -87.94, 42.05, -87.52)
    "losangeles" = @(33.70, -118.67, 34.34, -118.15)
    "miami"      = @(25.70, -80.40, 26.30, -80.10)
    "nowyjork"   = @(40.49, -74.26, 40.92, -73.70)

    # Ontario ma twardy termin: firmy zatrudniajace 20+ osob musza zlozyc
    # raport zgodnosci z dostepnoscia do 31 grudnia 2026. Zeby go zlozyc,
    # musza najpierw wiedziec, czy ich strona jest zgodna - a to jest dokladnie
    # ta usluga, ktora umiemy wykonac. Zadne inne miasto na tej liscie nie ma
    # obowiazku z data.
    "toronto"    = @(43.58, -79.64, 43.86, -79.12)
}

# WAZNE: dopasowanie dokladne, nie wyrazenie regularne.
# Zapis ~"^(restaurant|cafe|...)$" wyglada zwiezlej, ale zmusza Overpass do
# przeszukiwania zamiast siegniecia do indeksu - przy wiekszym obszarze serwer
# zrywa polaczenie. Osobne linie z "=" sa brzydsze i kilkadziesiat razy szybsze.
# Liczba wartosci przeklada sie wprost na wage zapytania: kazda daje dwie linie
# (node + way). Piec wartosci to dziesiec zapytan w jednym kwadracie - publiczny
# Overpass tego nie przyjmuje i zwraca blad wygladajacy jak awaria serwera.
# Udana zbiorka Chicago uzywala dwoch wartosci, czyli czterech zapytan. Trzymamy
# sie tego; szersze zestawy sa dostepne swiadomie przez -Szeroko.
# Hotele i kliniki dodane 16.08.2026. Powod: restauracje okazaly sie zlym celem -
# naprawa strony to kilkaset dolarow, wiec agencji nie oplaca sie placic za taki
# kontakt, a wiekszosc lokali nie przekracza progu zatrudnienia z AODA. Hotel
# i klinika to wieksza organizacja i drozsza strona.
$Wartosci = @{
    "gastronomia" = @{ klucz = "amenity"; lista = @("restaurant","cafe") }
    "moda"        = @{ klucz = "shop";    lista = @("clothes","shoes") }
    "hotele"      = @{ klucz = "tourism"; lista = @("hotel","motel") }
    "kliniki"     = @{ klucz = "amenity"; lista = @("clinic","doctors") }
}
$WartosciSzerokie = @{
    "gastronomia" = @{ klucz = "amenity"; lista = @("restaurant","cafe","fast_food","bar","pub") }
    "moda"        = @{ klucz = "shop";    lista = @("clothes","shoes","boutique","jewelry","bag") }
    "hotele"      = @{ klucz = "tourism"; lista = @("hotel","motel","guest_house","hostel","apartment") }
    "kliniki"     = @{ klucz = "amenity"; lista = @("clinic","doctors","dentist","veterinary","pharmacy") }
}
if ($Szeroko) { $Wartosci = $WartosciSzerokie }

function Get-Czesci {
    param([string]$Rodzaj, [string]$Bbox)
    $grupy = if ($Rodzaj -eq "wszystko") { @("gastronomia","moda") } else { @($Rodzaj) }
    $linie = New-Object System.Collections.Generic.List[string]
    foreach ($g in $grupy) {
        $k = $Wartosci[$g].klucz
        foreach ($v in $Wartosci[$g].lista) {
            $linie.Add("  node[`"$k`"=`"$v`"][`"website`"]($Bbox);")
            $linie.Add("  way[`"$k`"=`"$v`"][`"website`"]($Bbox);")
        }
    }
    return ($linie -join "`n")
}

if (-not $OutputFile) { $OutputFile = "domeny-$Miasto-$Rodzaj.txt" }

# Kolejnosc ma znaczenie i zmienia sie w czasie - te instancje to darmowa
# infrastruktura spoleczna, ktora regularnie pada albo przechodzi aktualizacje bazy.
# Sprawdzone: glowny serwer bywa najszybszy, lustra bywaja martwe.
# Instancje regionalne (np. osm.ch) pomijamy - zwracaja pustke dla USA.
$Serwery = @(
    "https://overpass-api.de/api/interpreter",
    "https://lz4.overpass-api.de/api/interpreter",
    "https://overpass.private.coffee/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter"
)
$UA = "a11y-leads-research/1.0 (open data research; kontakt w OSM wiki)"

function Invoke-Overpass {
    param([string]$Query, [int]$Prob = 2)
    $body = [Text.Encoding]::UTF8.GetBytes("data=" + [Uri]::EscapeDataString($Query))
    for ($p = 1; $p -le $Prob; $p++) {
        $pierwszy = $true
        foreach ($srv in $Serwery) {
            # Przerwa MIEDZY serwerami, nie tylko miedzy kwadratami.
            # Bez niej skrypt wysylal osiem zadan w kilka sekund (4 serwery x 2
            # proby), co wyglada jak atak i wlacza ograniczanie po stronie
            # Overpassa. Diagnoza z 6.08.2026: to samo zapytanie odrzucone przez
            # skrypt przechodzilo bez problemu, gdy wysylac je co kilkanascie
            # sekund. Wina nie lezala w wadze zapytania, tylko w seryjnosci.
            if (-not $pierwszy) { Start-Sleep -Seconds 10 }
            $pierwszy = $false
            try {
                $req = Invoke-WebRequest -Uri $srv -Method Post -Body $body `
                       -ContentType "application/x-www-form-urlencoded" `
                       -UserAgent $UA -TimeoutSec 120 -ErrorAction Stop
                return ($req.Content | ConvertFrom-Json)
            } catch {
                # Tresc bledu MUSI byc widoczna. Polykanie jej kosztowalo trzy
                # godziny zgadywania, czy winna jest waga zapytania, wielkosc
                # kwadratu, czy limit zadan - podczas gdy to samo zapytanie
                # wysylane recznie przechodzilo bez problemu.
                $nazwa = $srv -replace 'https://|/api.*',''
                $kod = ""
                if ($_.Exception.Response) { $kod = " [HTTP " + [int]$_.Exception.Response.StatusCode + "]" }
                Write-Host ("  brak odpowiedzi: $nazwa$kod - " + $_.Exception.Message) -ForegroundColor DarkGray
            }
        }
        if ($p -lt $Prob) {
            Write-Host ("  wszystkie serwery odmowily - czekam 20 s i probuje ponownie") -ForegroundColor DarkYellow
            Start-Sleep -Seconds 20
        }
    }
    return $null
}

function Get-Domena {
    param([string]$Url)
    if (-not $Url) { return $null }
    $u = $Url.Trim()
    if ($u -notmatch '^https?://') { $u = "https://$u" }
    try   { $h = ([Uri]$u).Host } catch { return $null }
    if (-not $h) { return $null }
    $h = $h.ToLower() -replace '^www\.', ''
    # portale spolecznosciowe i agregatory - to nie sa strony firmowe
    if ($h -match 'facebook|instagram|linktr\.ee|linktree|twitter|x\.com|yelp|tripadvisor|doordash|ubereats|grubhub|opentable|square\.site|toasttab|clover\.com|wixsite|blogspot|google\.') { return $null }
    if ($h -notmatch '\.[a-z]{2,}$') { return $null }
    return $h
}

# --- kafelkowanie obszaru ---

$o = $Obszary[$Miasto]
$s = $o[0]; $w = $o[1]; $n = $o[2]; $e = $o[3]

$kafelki = New-Object System.Collections.Generic.List[object]
for ($lat = $s; $lat -lt $n; $lat += $Kafelek) {
    for ($lon = $w; $lon -lt $e; $lon += $Kafelek) {
        $kafelki.Add(@(
            [math]::Round($lat,4),
            [math]::Round($lon,4),
            [math]::Round([math]::Min($lat + $Kafelek, $n),4),
            [math]::Round([math]::Min($lon + $Kafelek, $e),4)
        ))
    }
}

Write-Host ("Obszar: {0}   rodzaj: {1}   kwadratow do sprawdzenia: {2}" -f $Miasto, $Rodzaj, $kafelki.Count) -ForegroundColor Cyan
Write-Host ""

$domeny = New-Object System.Collections.Generic.HashSet[string]

# Nazwa firmy z OSM jest jedynym pewnym sposobem sprawdzenia, czy domena nadal
# nalezy do tej firmy. Bez niej nie odroznimy dzialajacej restauracji od domeny
# przejetej przez spamerow po jej zamknieciu - a to sie zdarza czesciej, niz
# sie wydaje: w zbiorze Chicago 6 domen serwowalo indonezyjski spam hazardowy,
# bo lokal sie zamknal, domena wygasla i ktos ja odkupil dla starych linkow.
# Pierwszy przebieg tej nazwy nie zapisywal i trzeba bylo zgadywac po tresci.
$nazwy = @{}
$obiekty = 0
$i = 0

foreach ($k in $kafelki) {
    $i++
    Write-Progress -Activity "Pobieram z OpenStreetMap" -Status "$i / $($kafelki.Count)" `
                   -PercentComplete (($i / $kafelki.Count) * 100)

    $bbox = "{0},{1},{2},{3}" -f $k[0], $k[1], $k[2], $k[3]
    $czesci = Get-Czesci -Rodzaj $Rodzaj -Bbox $bbox
    $q = "[out:json][timeout:90];`n(`n$czesci`n);`nout tags 2000;"

    $r = Invoke-Overpass $q
    if ($r -and $r.elements) {
        $obiekty += $r.elements.Count
        foreach ($el in $r.elements) {
            $dom = Get-Domena $el.tags.website
            if ($dom) {
                [void]$domeny.Add($dom)
                if ($el.tags.name -and -not $nazwy.ContainsKey($dom)) {
                    $nazwy[$dom] = ($el.tags.name -replace "`t", " ").Trim()
                }
            }
        }
    }
    Write-Host ("  {0,3}/{1}  obiektow lacznie: {2}   unikalnych domen: {3}" -f $i, $kafelki.Count, $obiekty, $domeny.Count)
    Start-Sleep -Milliseconds $PrzerwaMs
}

Write-Progress -Activity "Pobieram z OpenStreetMap" -Completed

$lista = @($domeny | Sort-Object)

# ZABEZPIECZENIE: nigdy nie nadpisuj istniejacego pliku pustym albo ubozszym wynikiem.
# Wyuczone na wlasnej szkodzie - nieudany przebieg skasowal 1593 zebrane domeny,
# bo serwer odmowil, a skrypt i tak zapisal zerowy rezultat na to samo miejsce.
if (Test-Path $OutputFile) {
    $stare = @(Get-Content $OutputFile -Encoding UTF8 | Where-Object { $_ -and $_ -notmatch '^\s*#' })
    if ($lista.Count -lt $stare.Count) {
        $kopia = "$OutputFile.$(Get-Date -Format 'yyyyMMdd-HHmmss').bak"
        Copy-Item $OutputFile $kopia
        Write-Host ""
        Write-Host "PRZERWANO ZAPIS." -ForegroundColor Red
        Write-Host ("Nowy wynik ma {0} domen, istniejacy plik ma {1}. Nie nadpisuje." -f $lista.Count, $stare.Count) -ForegroundColor Yellow
        Write-Host ("Kopia na wszelki wypadek: {0}" -f $kopia) -ForegroundColor DarkGray
        Write-Host "Jesli chcesz nadpisac mimo to - usun plik recznie albo podaj inna nazwe." -ForegroundColor DarkGray
        return
    }
}
$naglowek = @(
    "# Domeny z OpenStreetMap (licencja ODbL)",
    "# Obszar: $Miasto   Rodzaj: $Rodzaj   Pobrano: $(Get-Date -Format 'yyyy-MM-dd HH:mm')",
    "# Obiektow w OSM: $obiekty   Unikalnych domen: $($lista.Count)",
    ""
)
[System.IO.File]::WriteAllLines($OutputFile, ($naglowek + $lista), (New-Object System.Text.UTF8Encoding($false)))

# Plik towarzyszacy: domena i nazwa firmy, rozdzielone tabulatorem.
# Osobny plik, bo lista domen musi zostac w formacie, ktory czyta skaner.
$plikNazw = [IO.Path]::ChangeExtension($OutputFile, ".nazwy.tsv")
if (-not [IO.Path]::IsPathRooted($plikNazw)) {
    $plikNazw = Join-Path (Get-Location).ProviderPath $plikNazw
}
$wiersze = New-Object System.Collections.Generic.List[string]
$wiersze.Add("domena`tnazwa")
foreach ($dm in $lista) {
    if ($nazwy.ContainsKey($dm)) { $wiersze.Add(("{0}`t{1}" -f $dm, $nazwy[$dm])) }
}
[System.IO.File]::WriteAllLines($plikNazw, $wiersze, (New-Object System.Text.UTF8Encoding($false)))
Write-Host ("Nazwy firm:          {0}  ({1} z {2})" -f $plikNazw, ($wiersze.Count - 1), $lista.Count) -ForegroundColor DarkGray

Write-Host ""
Write-Host "=== WYNIK ===" -ForegroundColor Green
Write-Host ("Obiektow z OSM:      {0}" -f $obiekty)
Write-Host ("Unikalnych domen:    {0}" -f $lista.Count) -ForegroundColor Yellow
Write-Host ("Zapisano do:         {0}" -f $OutputFile)
Write-Host ""
Write-Host "Nastepny krok:" -ForegroundColor Cyan
Write-Host "  .\Find-A11yLeads.ps1 -InputFile $OutputFile -OutputFile leady.csv"
