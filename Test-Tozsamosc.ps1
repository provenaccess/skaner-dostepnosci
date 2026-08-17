<#
    Test-Tozsamosc.ps1

    Sprawdza, czy domena nadal nalezy do firmy, ktora podaje OpenStreetMap.

    Po co: OSM zapisuje adres strony w dniu, w ktorym ktos go wpisal, i nikt go
    nie poprawia, gdy firma sie zamyka. Domena wygasa, wykupuja ja spamerzy dla
    starych linkow przychodzacych i serwuja co innego. W zbiorze Chicago
    dotyczylo to 6 domen na 1133 - kazda z nich trafilaby do klienta jako
    "restauracja z naruszeniami dostepnosci", a prowadzila do kasyna online.

    Jeden taki rekord w dostawie kosztuje klienta. Dlatego to sprawdzenie jest
    obowiazkowe przed publikacja i przed kazda dostawa.

    ROZNICA WOBEC Test-Wlamanie.ps1: tamten szuka konkretnego spamu hazardowego.
    Ten sprawdza tozsamosc, wiec lapie takze domeny sprzedane, zaparkowane,
    przekierowane i po prostu nie te co trzeba.

    Uzycie:
        .\Test-Tozsamosc.ps1 -InputFile raport-chicago.csv
        .\Test-Tozsamosc.ps1 -InputFile raport-chicago.csv -PlikNazw chicago-gastro.nazwy.tsv
        .\Test-Tozsamosc.ps1 -InputFile raport-chicago.csv -Rdap
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InputFile,

    # Plik z Get-Domains.ps1: domena TAB nazwa firmy.
    # Bez niego dziala tryb zapasowy, oparty tylko na tresci strony.
    [string]$PlikNazw = "",

    # Slowa, ktore powinny wystapic na stronie z tej branzy.
    [string]$Branza = "gastronomia",

    # Miasto lub region, ktory powinien byc wspomniany.
    [string]$Region = "Chicago",

    # Dla podejrzanych domen dopisuje date rejestracji z RDAP.
    # UWAGA: to slabszy sygnal, niz zakladalem. Sprawdzenie na 6 przejetych
    # domenach dalo daty z lat 2011-2020, czyli sprzed przejecia - bo domena
    # przeniesiona na nowego wlasciciela zachowuje pierwotna date rejestracji.
    # Swieza data pojawia sie tylko wtedy, gdy domena faktycznie wygasla
    # i zostala zarejestrowana od zera. Zostawione jako informacja pomocnicza,
    # domyslnie wylaczone. Rozstrzygaja sygnaly z tresci strony.
    [switch]$Rdap,

    [int]$TimeoutSec = 15,
    [int]$DelayMs = 300,
    [string]$OutputFile = "tozsamosc.csv"
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0 Safari/537.36"

if (-not (Test-Path $InputFile)) { throw "Nie znaleziono pliku: $InputFile" }
$InputFile = (Resolve-Path $InputFile).ProviderPath
if (-not [IO.Path]::IsPathRooted($OutputFile)) {
    $OutputFile = Join-Path (Get-Location).ProviderPath $OutputFile
}

$SlowaBranzowe = @{
    "gastronomia" = @("menu","reservation","hours","order online","takeout","delivery",
                      "dine","cuisine","chef","lunch","dinner","brunch","catering","restaurant","cafe")
    "moda"        = @("shop","cart","size","checkout","collection","clothing","apparel",
                      "shipping","returns","store")
}

$SpamHazardu = '(?i)\b(gacor|maxwin|togel|judi|situs|bandar|slot online|rtp live|pragmatic play)\b'
$Parkowana   = '(?i)(this domain (is|may be) for sale|buy this domain|domain is parked|parkingcrew|sedoparking|afternic|hugedomains)'

# Czy to w ogole jest strona? Ta sama logika co w skanerze - trzymana tutaj
# osobno celowo, bo caly sens tego skryptu polega na tym, ze nie korzysta
# z kodu skanera. Zgodnosc obu implementacji cos znaczy, wspolny kod nie.
function Get-RodzajOdpowiedzi {
    param([string]$Html)
    if (-not $Html) { return "brak odpowiedzi" }
    if ($Html -notmatch '(?is)<html\b|<body\b|<!doctype\s+html') { return "nie jest strona HTML" }

    $t = ($Html -replace '(?s)<script.*?</script>','' -replace '(?s)<style.*?</style>','' `
                -replace '(?s)<[^>]+>',' ') -replace '\s+',' '
    $t = $t.Trim()

    $domyslne = '(?i)(welcome to your (brand new )?web hosting|default web( site)? page|' +
                'apache2? (ubuntu|debian|centos) default page|welcome to nginx|' +
                'iis windows server|it works!|index of /|' +
                'this domain (name )?(is|may be) for sale|buy this domain|' +
                'domain (is )?(parked|for sale)|parkingcrew|sedoparking|hugedomains|afternic)'
    if ($t -match $domyslne) { return "strona parkingowa lub domyslna serwera" }

    if ($t.Length -lt 600 -and $t -match '(?i)(site en construction|under construction|coming soon|strona w budowie)') {
        return "strona w budowie"
    }
    if ($t.Length -lt 800 -and $t -match '(?i)(page not found|nie znaleziono strony|404 error|error 404)') {
        return "strona bledu mimo kodu 200"
    }
    if ($t.Length -lt 200) { return "strona praktycznie pusta" }
    return "ok"
}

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

# Z nazwy firmy bierzemy slowa znaczace. "The", "and", "restaurant" wystepuja
# wszedzie, wiec ich obecnosc niczego nie dowodzi.
function Slowa-Znaczace {
    param([string]$Nazwa)
    $puste = @("the","and","of","in","at","on","a","an","restaurant","cafe","bar",
               "grill","kitchen","chicago","pizza","co","inc","llc")
    $w = @($Nazwa.ToLower() -split '[^a-z0-9]+' | Where-Object { $_.Length -ge 3 -and $puste -notcontains $_ })
    return $w
}

function Sprawdz-Rdap {
    param([string]$Domena)
    $tld = ($Domena -split '\.')[-1]
    try {
        $r = Invoke-RestMethod -Uri "https://rdap.org/domain/$Domena" -TimeoutSec 15 -ErrorAction Stop
        $rej = @($r.events | Where-Object { $_.eventAction -eq 'registration' })
        if ($rej.Count -gt 0) { return ([datetime]$rej[0].eventDate).ToString('yyyy-MM-dd') }
    } catch { }
    return ""
}

# --- wczytanie nazw, jesli sa ---
$nazwy = @{}
if ($PlikNazw -and (Test-Path $PlikNazw)) {
    foreach ($l in (Get-Content $PlikNazw -Encoding UTF8 | Select-Object -Skip 1)) {
        $cz = $l -split "`t"
        if ($cz.Count -ge 2 -and $cz[0]) { $nazwy[$cz[0].Trim()] = $cz[1].Trim() }
    }
    Write-Host ("Wczytano nazwy firm: {0}" -f $nazwy.Count) -ForegroundColor DarkGray
} else {
    Write-Host "Brak pliku z nazwami - tryb zapasowy, oparty tylko na tresci strony." -ForegroundColor Yellow
    Write-Host "Zbieraj nazwy przez Get-Domains.ps1, wtedy sprawdzenie jest pewniejsze." -ForegroundColor DarkGray
}

$dane = @(Import-Csv $InputFile -Encoding UTF8)
$doSprawdzenia = @($dane | Where-Object { $_.Uwagi -eq 'ok' })
$slowa = $SlowaBranzowe[$Branza]

Write-Host ""
Write-Host ("Sprawdzam tozsamosc {0} domen" -f $doSprawdzenia.Count) -ForegroundColor Cyan
Write-Host ""

$wyniki = New-Object System.Collections.Generic.List[object]
$i = 0
foreach ($w in $doSprawdzenia) {
    $i++
    $d = $w.Domena
    Write-Progress -Activity "Sprawdzam tozsamosc" -Status "$i / $($doSprawdzenia.Count)  -  $d" `
                   -PercentComplete (($i / $doSprawdzenia.Count) * 100)

    $html = Pobierz $d
    if (-not $html) {
        $wyniki.Add([pscustomobject]@{ Domena=$d; Werdykt="brak odpowiedzi"; Powod=""; NazwaOsm=""; Zarejestrowana="" })
        continue
    }

    # Najpierw: czy to w ogole jest strona. Bez tego reszta sprawdzen nie ma
    # sensu - nie da sie szukac nazwy firmy na odpowiedzi JSON.
    $rodzaj = Get-RodzajOdpowiedzi $html
    if ($rodzaj -ne "ok") {
        $wyniki.Add([pscustomobject]@{ Domena=$d; Werdykt="odrzucona"; Powod=$rodzaj; NazwaOsm=""; Zarejestrowana="" })
        Write-Host ("  ODRZUCONA  {0}  -  {1}" -f $d, $rodzaj) -ForegroundColor Red
        Start-Sleep -Milliseconds $DelayMs
        continue
    }

    $powody = New-Object System.Collections.Generic.List[string]

    # 1. spam hazardowy
    $spam = ([regex]::Matches($html, $SpamHazardu)).Count
    if ($spam -ge 3) { $powody.Add("spam hazardowy ($spam)") }

    # 2. domena zaparkowana lub na sprzedaz
    if ($html -match $Parkowana) { $powody.Add("domena zaparkowana lub na sprzedaz") }

    # 3. slowa branzowe
    $trafioneSlowa = @($slowa | Where-Object { $html -match [regex]::Escape($_) })
    if ($trafioneSlowa.Count -eq 0) { $powody.Add("brak slow branzowych") }

    # 4. marker geograficzny
    $maRegion = ($html -match [regex]::Escape($Region))
    $maTelUS  = ($html -match '(?<!\d)(\(\d{3}\)\s?|\d{3}[-.\s])\d{3}[-.\s]\d{4}(?!\d)')
    if (-not $maRegion -and -not $maTelUS) { $powody.Add("brak markera geograficznego") }

    # 5. nazwa firmy z OSM
    $nazwaOsm = ""
    if ($nazwy.ContainsKey($d)) {
        $nazwaOsm = $nazwy[$d]
        $znaczace = Slowa-Znaczace $nazwaOsm
        if ($znaczace.Count -gt 0) {
            $trafione = @($znaczace | Where-Object { $html -match [regex]::Escape($_) })
            if ($trafione.Count -eq 0) { $powody.Add("nazwa firmy nie wystepuje na stronie") }
        }
    }

    # Werdykt. Nazwa firmy wazy najwiecej, bo jest jedynym sygnalem wprost
    # wiazacym domene z konkretna firma. Reszta to poszlaki.
    $werdykt = "ok"
    if ($powody -contains "nazwa firmy nie wystepuje na stronie" -and $powody.Count -ge 2) { $werdykt = "odrzucona" }
    elseif ($spam -ge 3) { $werdykt = "odrzucona" }
    elseif ($powody.Count -ge 2) { $werdykt = "podejrzana" }
    elseif ($powody.Count -eq 1) { $werdykt = "do obejrzenia" }

    $zarej = ""
    if ($Rdap -and $werdykt -ne "ok") { $zarej = Sprawdz-Rdap $d }

    $wyniki.Add([pscustomobject]@{
        Domena         = $d
        Werdykt        = $werdykt
        Powod          = ($powody -join "; ")
        NazwaOsm       = $nazwaOsm
        Zarejestrowana = $zarej
    })

    if ($werdykt -eq "odrzucona") {
        Write-Host ("  ODRZUCONA  {0}  -  {1}" -f $d, ($powody -join "; ")) -ForegroundColor Red
    }
    if ($i % 100 -eq 0) { Write-Host ("  {0}/{1} gotowe" -f $i, $doSprawdzenia.Count) -ForegroundColor DarkGray }
    Start-Sleep -Milliseconds $DelayMs
}
Write-Progress -Activity "Sprawdzam tozsamosc" -Completed

$wyniki | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8

Write-Host ""
Write-Host "=== WYNIK ===" -ForegroundColor Green
$wyniki | Group-Object Werdykt | Sort-Object Count -Descending |
    ForEach-Object { "{0,-18} {1,5}" -f $_.Name, $_.Count }
Write-Host ""
Write-Host ("Zapisano: {0}" -f $OutputFile)
Write-Host ""
Write-Host "Domeny 'odrzucona' wykluczamy ze statystyk i z dostaw." -ForegroundColor Yellow
Write-Host "Domeny 'podejrzana' obejrzyj recznie zanim cokolwiek wyslesz." -ForegroundColor DarkGray
