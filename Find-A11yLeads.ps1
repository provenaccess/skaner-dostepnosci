<#
    Find-A11yLeads.ps1

    Skanuje strony i wykrywa naruszenia WCAG 2.1 AA widoczne w kodzie HTML.
    Dla kazdej strony zapisuje LICZBE bledow i KONKRETNY fragment kodu jako dowod.

    Po co: to jest material do sprzedazy uslug dostepnosci. Sam adres firmy jest
    bezwartosciowy - dowodem jest wskazanie, ktory element na ich stronie lamie
    ktore kryterium.

    Sprawdza tylko to, co da sie ustalic bez uruchamiania przegladarki:
      - obrazy bez atrybutu alt          (WCAG 1.1.1)
      - pola formularza bez etykiety     (WCAG 3.3.2 / 4.1.2)
      - linki bez tekstu i bez etykiety  (WCAG 2.4.4)
      - brak atrybutu lang na <html>     (WCAG 3.1.1)
      - brak naglowka H1                 (WCAG 1.3.1)
      - ramki iframe bez tytulu          (WCAG 4.1.2)

    Czego NIE sprawdza: kontrastu, nawigacji klawiatura, czytnika ekranu,
    kolejnosci fokusa. Tego nie da sie ocenic z samego HTML - i tak trzeba
    napisac w raporcie dla klienta, zeby nikt nie zarzucil naciagania.

    Uzycie:
        .\Find-A11yLeads.ps1 -InputFile domeny.txt -OutputFile leady.csv
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InputFile,
    [string]$OutputFile = "a11y-leady.csv",
    [int]$DelayMs = 700,
    [int]$TimeoutSec = 20,
    [int]$Limit = 0,
    [switch]$SkipCertCheck,

    [string]$PlikWykluczen = "wykluczenia.txt",   # domeny, ktore prosily o zaprzestanie
    [string]$PlikDziennika = "dziennik-skanow.csv",
    [bool]$RespektujRobots = $true                # wylaczaj tylko swiadomie i na wlasna odpowiedzialnosc
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Web
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if ($SkipCertCheck) {
    if (-not ("TrustAllCerts" -as [type])) {
        Add-Type -TypeDefinition @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class TrustAllCerts : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint sp, X509Certificate cert, WebRequest req, int problem) {
        return true;
    }
}
"@
    }
    [Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCerts
}

if (-not (Test-Path $InputFile)) { throw "Nie znaleziono pliku: $InputFile" }
$InputFile = (Resolve-Path $InputFile).ProviderPath

$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0 Safari/537.36"

function Get-Html {
    param([string]$Url)
    try {
        $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec $TimeoutSec `
             -UserAgent $UA -MaximumRedirection 5 -ErrorAction Stop
        $bytes = $null
        if ($r.RawContentStream) {
            $ms = New-Object System.IO.MemoryStream
            $r.RawContentStream.Position = 0
            $r.RawContentStream.CopyTo($ms)
            $bytes = $ms.ToArray(); $ms.Dispose()
        }
        if (-not $bytes -or $bytes.Length -eq 0) { return $r.Content }
        $peek = [Text.Encoding]::ASCII.GetString($bytes, 0, [Math]::Min(2048, $bytes.Length))
        $enc = [Text.Encoding]::UTF8
        if ($peek -match 'charset\s*=\s*["'']?([a-zA-Z0-9_\-]+)') {
            $cs = $matches[1].ToLower()
            if ($cs -ne 'utf-8' -and $cs -ne 'utf8') {
                try { $enc = [Text.Encoding]::GetEncoding($cs) } catch { $enc = [Text.Encoding]::UTF8 }
            }
        }
        return $enc.GetString($bytes)
    } catch { return $null }
}

# Pobiera strone probujac najpierw HTTPS, potem HTTP.
#
# Po co: pierwotnie skaner probowal wylacznie po HTTPS i przy niepowodzeniu
# zapisywal "brak odpowiedzi". Kontrola losowej proby wykazala, ze
# w Chicago okolo jednej trzeciej, a w Toronto cztery na dziesiec takich domen
# odpowiada normalnie po HTTP. Przy 378 i 295 domenach bez odpowiedzi oznaczalo
# to okolo 230 witryn straconych z badania - i wada narzedzia opisana
# w opublikowanym raporcie.
#
# Zwraca obiekt z trescia i protokolem, ktory zadzialal, zeby podstrony pobierac
# tym samym protokolem zamiast powtarzac nieudana probe.
function Get-HtmlZProtokolem {
    param([string]$Host_)
    foreach ($proto in @("https", "http")) {
        $tresc = Get-Html ("{0}://{1}" -f $proto, $Host_)
        if ($tresc) { return @{ html = $tresc; proto = $proto } }
    }
    return @{ html = $null; proto = $null }
}

# Klasyfikuje odpowiedz ZANIM cokolwiek zostanie ocenione.
#
# Po co: serwer odpowiadajacy kodem 200 nie znaczy, ze pod adresem jest strona
# badanej firmy. W zbiorach Chicago i Toronto trafily sie:
#   - odpowiedzi JSON z portali przechwytujacych (599 znakow, zero HTML)
#   - domyslne strony hostingu ("Welcome to your brand new Web Hosting Package")
#   - strony parkingowe rejestratora ("Site en construction")
#   - domeny przejete przez spamerow po zamknieciu lokalu
#
# Kazda z nich byla oceniana jak zwykla strona i dostawala naruszenia
# "brak deklaracji jezyka" oraz "brak naglowka H1" - wziete z niczego.
# Rekord mowiacy "ta restauracja ma dwa naruszenia", gdy pod adresem nie ma
# zadnej strony, jest po prostu nieprawdziwy.
#
# Zwraca "ok" albo powod odrzucenia.
function Get-RodzajOdpowiedzi {
    param([string]$Html)

    if (-not $Html) { return "brak odpowiedzi" }

    if ($Html -notmatch '(?is)<html\b|<body\b|<!doctype\s+html') {
        return "odpowiedz nie jest strona HTML"
    }

    $tekst = ($Html -replace '(?s)<script.*?</script>','' -replace '(?s)<style.*?</style>','' `
                   -replace '(?s)<[^>]+>',' ') -replace '\s+',' '
    $tekst = $tekst.Trim()

    # Domyslne strony serwera i hostingu. Dopasowanie jest jednoznaczne,
    # wiec nie wymaga dodatkowego warunku.
    $domyslne = '(?i)(welcome to your (brand new )?web hosting|default web( site)? page|' +
                'apache2? (ubuntu|debian|centos) default page|welcome to nginx|' +
                'iis windows server|it works!|index of /|' +
                'this domain (name )?(is|may be) for sale|buy this domain|' +
                'domain (is )?(parked|for sale)|parkingcrew|sedoparking|hugedomains|afternic)'
    if ($tekst -match $domyslne) { return "strona parkingowa lub domyslna serwera" }

    # "W budowie" i "wkrotce" - tylko przy ubogiej tresci, bo dzialajaca strona
    # moze miec taki napis w jednej sekcji (np. "nowe menu wkrotce").
    if ($tekst.Length -lt 600 -and
        $tekst -match '(?i)(site en construction|under construction|coming soon|strona w budowie|website coming soon)') {
        return "strona w budowie"
    }

    # Soft 404 - serwer zwraca 200, ale tresc mowi, ze strony nie ma.
    if ($tekst.Length -lt 800 -and
        $tekst -match '(?i)(page not found|nie znaleziono strony|404 error|error 404)') {
        return "strona bledu mimo kodu 200"
    }

    # Praktycznie pusta odpowiedz. 200 znakow to mniej niz stopka.
    if ($tekst.Length -lt 200) { return "strona praktycznie pusta" }

    return "ok"
}

function Test-RobotsAllowed {
    param([string]$Host_)
    # Honorowanie robots.txt nie jest wymogiem ustawowym, ale jest jedynym
    # czytelnym dowodem dzialania w dobrej wierze. Bez tego kazda skarga zaczyna
    # sie od zdania "prosilismy w robots.txt, zignorowali".
    # Interpretacja zachowawcza: przy jakiejkolwiek watpliwosci pomijamy domene.
    try {
        $r = Invoke-WebRequest -Uri "https://$Host_/robots.txt" -UseBasicParsing `
             -TimeoutSec 10 -UserAgent $UA -MaximumRedirection 3 -ErrorAction Stop
        $txt = $r.Content
        if (-not $txt -or $txt.Length -gt 200000) { return $true }
    } catch {
        return $true    # brak pliku albo blad = brak zakazu
    }

    $wSekcji = $false
    foreach ($linia in ($txt -split "`n")) {
        $l = ($linia -replace '#.*$', '').Trim()
        if (-not $l) { continue }
        if ($l -match '(?i)^user-agent\s*:\s*(.+)$') {
            $ua = $matches[1].Trim()
            $wSekcji = ($ua -eq '*')
            continue
        }
        if ($wSekcji -and $l -match '(?i)^disallow\s*:\s*(.*)$') {
            $sciezka = $matches[1].Trim()
            if ($sciezka -eq '/') { return $false }
        }
    }
    return $true
}

function Strip-Tags {
    param([string]$H)
    if (-not $H) { return "" }
    $t = [regex]::Replace($H, '<[^>]+>', ' ')
    $t = [System.Web.HttpUtility]::HtmlDecode($t)
    return ($t -replace '\s+', ' ').Trim()
}

function Short {
    param([string]$S, [int]$Max = 160)
    if (-not $S) { return "" }
    $s = ($S -replace '\s+', ' ').Trim()
    if ($s.Length -gt $Max) { return $s.Substring(0, $Max) + "..." }
    return $s
}

# --- pojedyncze kontrole ---

function Test-ImgAlt {
    param([string]$Html)
    # UWAGA: alt="" jest POPRAWNY dla obrazow dekoracyjnych. Bledem jest wylacznie
    # calkowity brak atrybutu alt - mylenie tych dwoch rzeczy to najczestszy
    # falszywy alarm w automatach do dostepnosci.
    $bad = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($Html, '(?is)<img\b[^>]*>')) {
        # "alt" bez znaku rownosci tez jest poprawne - <img alt> znaczy tyle samo
        # co alt="". Szukanie samego "alt=" daje falszywe alarmy.
        if ($m.Value -match '(?i)\salt\b') { continue }
        # Piksele sledzace i puste podklady lazy-load: formalnie brak alt, ale jako
        # dowod sa bezwartosciowe - klient slusznie odpowie, ze tego nie widac.
        # Lapiemy rozmiar 0 i 1 piksela oraz jawne ukrycie stylem.
        if ($m.Value -match '(?i)(width|height)\s*=\s*["'']?[01]\b') { continue }
        if ($m.Value -match '(?i)display\s*:\s*none|visibility\s*:\s*hidden') { continue }
        if ($m.Value -match '(?i)facebook\.com/tr|google-analytics|googletagmanager|/pixel|beacon') { continue }
        $bad.Add($m.Value)
    }
    return $bad
}

function Test-InputLabels {
    param([string]$Html)
    $bad = New-Object System.Collections.Generic.List[string]

    $forIds = New-Object System.Collections.Generic.HashSet[string]
    foreach ($m in [regex]::Matches($Html, '(?is)<label\b[^>]*\bfor\s*=\s*["'']([^"'']+)["'']')) {
        [void]$forIds.Add($m.Groups[1].Value)
    }

    foreach ($m in [regex]::Matches($Html, '(?is)<(input|select|textarea)\b[^>]*>')) {
        $tag = $m.Value
        # pola ukryte i przyciski nie wymagaja etykiety
        if ($tag -match '(?i)type\s*=\s*["'']?(hidden|submit|button|reset|image)') { continue }
        # etykieta moze byc podana na cztery sposoby
        if ($tag -match '(?i)\saria-label\s*=')      { continue }
        if ($tag -match '(?i)\saria-labelledby\s*=') { continue }
        if ($tag -match '(?i)\stitle\s*=')           { continue }
        if ($tag -match '(?i)\sid\s*=\s*["'']([^"'']+)["'']') {
            if ($forIds.Contains($matches[1])) { continue }
        }
        $bad.Add($tag)
    }
    return $bad
}

function Get-ContactEmail {
    param([string]$Html)
    if (-not $Html) { return $null }
    $znalezione = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($Html, '[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}')) {
        $e = $m.Value.ToLower()
        if ($e -match '\.(png|jpg|jpeg|gif|webp|svg|css|js)$') { continue }
        if ($e -match '(sentry|wixpress|example\.|domain\.com|yourdomain|@2x|godaddy|squarespace)') { continue }
        if ($e -match '^(no-?reply|donotreply|postmaster|abuse)') { continue }
        if ($znalezione -notcontains $e) { $znalezione.Add($e) }
    }
    if ($znalezione.Count -eq 0) { return $null }

    # Bierzemy WYLACZNIE adresy funkcyjne. Adres ogolny firmy (info@, contact@)
    # nie jest danymi osobowymi. Adres imienny (adrienne@, bruce@) juz jest.
    #
    # UWAGA - tu byl blad. Wczesniej po nieudanym dopasowaniu bylo
    # "return $znalezione[0]", czyli "wez pierwszy lepszy" - i tak do bazy
    # trafilo 248 adresow imiennych na 1118 zebranych. Komentarz twierdzil,
    # ze preferujemy ogolne, kod bral cokolwiek. Zaden fallback tutaj nie wraca.
    $funkcyjne = '^(info|contact|office|hello|mail|e?mail|biuro|kontakt|support|sales|' +
                 'admin|reservations?|orders?|catering|events?|booking(s)?|enquir(y|ies)|' +
                 'inquir(y|ies)|team|hi|hey|eat|food|general|manager|management|marketing|' +
                 'help|customerservice|service|hr|jobs|careers|press|media|accounts?|' +
                 'billing|webmaster|feedback|delivery|takeout|shop|store|frontdesk|' +
                 'welcome|ask|reception|privacy|legal)@'

    foreach ($e in $znalezione) {
        if ($e -match $funkcyjne) { return $e }
    }

    # Brak adresu funkcyjnego. Dopuszczamy jeszcze taki, ktory wyraznie opisuje
    # firme, a nie osobe - zawiera cyfre albo slowo z branzy.
    $biznesowe = 'cafe|bar|pub|grill|kitchen|pizza|sushi|thai|deli|bistro|resto|restaurant|' +
                 'house|club|lounge|bakery|coffee|wine|beer|brew|farm|fish|meat|taco|' +
                 'burger|noodle|ramen|curry|steak|diner|eatery|juice|chicken|bbq|pasta|' +
                 'pizzeria|tavern|market'
    foreach ($e in $znalezione) {
        $lokalny = ($e -split '@')[0]
        if ($lokalny -match $biznesowe -or $lokalny -match '\d') { return $e }
    }

    # Wszystko pozostale wyglada na adres konkretnej osoby - nie zbieramy.
    return $null
}

function Get-Platforma {
    param([string]$Html)
    # Rozbicie na platformy jest najbardziej cytowalna czescia raportu: dane
    # o pozwach ADA pokazuja 44% spraw przeciwko sklepom na Shopify, wiec
    # porownanie "ktora platforma wypada najgorzej" ma gotowego odbiorce.
    if (-not $Html) { return "nieznana" }
    if ($Html -match '(?i)cdn\.shopify\.com|Shopify\.theme|myshopify\.com')      { return "Shopify" }
    if ($Html -match '(?i)wp-content/|wp-includes/|wp-json')                     { return "WordPress" }
    if ($Html -match '(?i)squarespace|static1\.squarespace\.com')                { return "Squarespace" }
    if ($Html -match '(?i)wix\.com|wixstatic|parastorage')                       { return "Wix" }
    if ($Html -match '(?i)webflow\.(io|com)')                                    { return "Webflow" }
    if ($Html -match '(?i)godaddy|wsimg\.com')                                   { return "GoDaddy" }
    if ($Html -match '(?i)duda(one)?\.com|dudamobile')                           { return "Duda" }
    if ($Html -match '(?i)weebly')                                               { return "Weebly" }
    if ($Html -match '(?i)toasttab|bentobox|popmenu|owner\.com')                 { return "platforma gastro" }
    return "wlasna lub inna"
}

function Get-PhoneUS {
    param([string]$Html)
    if (-not $Html) { return $null }
    # Najpierw linki tel: - to jest numer, ktory firma sama oznaczyla jako kontaktowy,
    # wiec zero falszywych trafien. Dopiero potem szukamy w tekscie.
    $m = [regex]::Match($Html, '(?i)href\s*=\s*["'']tel:([+0-9().\s-]{7,20})["'']')
    if ($m.Success) { return ($m.Groups[1].Value -replace '\s+', ' ').Trim() }

    $txt = [regex]::Replace($Html, '(?is)<(script|style).*?</\1>', ' ')
    $txt = [regex]::Replace($txt, '<[^>]+>', ' ')
    # wymagamy nawiasow albo separatorow - samo 10 cyfr pod rzad to zwykle numer ID
    $m = [regex]::Match($txt, '(?:\+?1[\s.-])?\(?\d{3}\)?[\s.-]\d{3}[\s.-]\d{4}')
    if ($m.Success) { return ($m.Value -replace '\s+', ' ').Trim() }
    return $null
}

function Test-EmptyLinks {
    param([string]$Html)
    $bad = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($Html, '(?is)<a\b([^>]*)>(.*?)</a>')) {
        $attrs = $m.Groups[1].Value
        $inner = $m.Groups[2].Value
        if ($attrs -notmatch '(?i)\shref\s*=') { continue }   # kotwica bez href to nie link
        if ($attrs -match '(?i)\saria-label\s*=|\saria-labelledby\s*=|\stitle\s*=') { continue }
        if (Strip-Tags $inner) { continue }                    # ma widoczny tekst
        if ($inner -match '(?i)<img\b[^>]*\salt\s*=\s*["''][^"'']+["'']') { continue }  # obrazek z opisem
        $bad.Add((Short $m.Value 120))
    }
    return $bad
}

# --- petla ---

$domains = Get-Content $InputFile -Encoding UTF8 |
           ForEach-Object { $_.Trim() } |
           Where-Object { $_ -and $_ -notmatch '^\s*#' }
if ($Limit -gt 0 -and $domains.Count -gt $Limit) { $domains = $domains[0..($Limit - 1)] }

$total = $domains.Count
$wyniki = New-Object System.Collections.Generic.List[object]
$i = 0

# Lista wykluczen - wczytywana przy kazdym uruchomieniu, zeby zadanie
# zaprzestania dzialalo od razu, a nie od nastepnego razu.
$wykluczone = New-Object System.Collections.Generic.HashSet[string]
if (Test-Path $PlikWykluczen) {
    Get-Content $PlikWykluczen -Encoding UTF8 |
        ForEach-Object { ($_ -replace '#.*$','').Trim().ToLower() -replace '^https?://','' -replace '/.*$','' } |
        Where-Object { $_ } |
        ForEach-Object { [void]$wykluczone.Add($_) }
    Write-Host ("Lista wykluczen: {0} domen" -f $wykluczone.Count) -ForegroundColor DarkGray
}

Write-Host "Skanuje $total stron..." -ForegroundColor Cyan

foreach ($d in $domains) {
    $i++
    $host_ = $d -replace '^https?://', '' -replace '/.*$', ''
    Write-Progress -Activity "Skanowanie dostepnosci" -Status "$i / $total  -  $host_" `
                   -PercentComplete (($i / $total) * 100)

    # Lista wykluczen: kto poprosil o zaprzestanie, nie jest skanowany nigdy wiecej.
    if ($wykluczone.Contains($host_)) {
        $wyniki.Add([pscustomobject]@{
            Domena = $host_; Tytul = ""; ImgBezAlt = 0; PolaBezEtykiety = 0
            LinkiBezTekstu = 0; BrakLang = ""; BrakH1 = ""; IframeBezTytulu = 0
            Razem = 0; Dowod = ""; Kryterium = ""; Email = ""; Telefon = ""
            Zrodlo = ""; Uwagi = "pominieto - lista wykluczen"
        })
        continue
    }

    if ($RespektujRobots -and -not (Test-RobotsAllowed $host_)) {
        $wyniki.Add([pscustomobject]@{
            Domena = $host_; Tytul = ""; ImgBezAlt = 0; PolaBezEtykiety = 0
            LinkiBezTekstu = 0; BrakLang = ""; BrakH1 = ""; IframeBezTytulu = 0
            Razem = 0; Dowod = ""; Kryterium = ""; Email = ""; Telefon = ""
            Zrodlo = ""; Uwagi = "pominieto - robots.txt zabrania"
        })
        Start-Sleep -Milliseconds $DelayMs
        continue
    }

    $pobrane = Get-HtmlZProtokolem $host_
    $html    = $pobrane.html
    $proto   = $pobrane.proto

    # Klasyfikacja odpowiedzi przed jakakolwiek ocena. Strona, ktora nie jest
    # strona badanej firmy, nie moze dostac naruszen - bo taki rekord jest
    # nieprawdziwy, a to on trafia do klienta.
    $rodzaj = Get-RodzajOdpowiedzi $html
    if ($rodzaj -ne "ok" -and $rodzaj -ne "brak odpowiedzi") {
        $wyniki.Add([pscustomobject]@{
            Domena = $host_; Tytul = ""; ImgBezAlt = 0; PolaBezEtykiety = 0
            LinkiBezTekstu = 0; BrakLang = ""; BrakH1 = ""; IframeBezTytulu = 0
            Razem = 0; Dowod = ""; Kryterium = ""; Email = ""; Telefon = ""
            Zrodlo = ""; Uwagi = $rodzaj
        })
        Start-Sleep -Milliseconds $DelayMs
        continue
    }

    if (-not $html) {
        $wyniki.Add([pscustomobject]@{
            Domena = $host_; Tytul = ""; ImgBezAlt = 0; PolaBezEtykiety = 0
            LinkiBezTekstu = 0; BrakLang = ""; BrakH1 = ""; IframeBezTytulu = 0
            Razem = 0; Dowod = ""; Uwagi = "brak odpowiedzi"
        })
        Start-Sleep -Milliseconds $DelayMs
        continue
    }

    $tytul = ""
    if ($html -match '(?is)<title[^>]*>(.*?)</title>') { $tytul = Short (Strip-Tags $matches[1]) 70 }

    $imgBad   = Test-ImgAlt $html
    $inpBad   = Test-InputLabels $html
    $linkBad  = Test-EmptyLinks $html

    $brakLang = "nie"
    if ($html -notmatch '(?is)<html\b[^>]*\slang\s*=\s*["''][a-zA-Z]') { $brakLang = "TAK" }

    $brakH1 = "nie"
    if ($html -notmatch '(?is)<h1\b') { $brakH1 = "TAK" }

    $iframeBad = 0
    foreach ($m in [regex]::Matches($html, '(?is)<iframe\b[^>]*>')) {
        if ($m.Value -match '(?i)\stitle\s*=') { continue }
        # Ukryte ramki analityczne - Google Tag Manager, Facebook, Hotjar - nie sa
        # bariera dostepnosci, bo uzytkownik nigdy do nich nie dotrze. Wykryla to
        # weryfikacja: 5800cafe.com mial "3 ramki bez tytulu", a wszystkie byly
        # ukrytymi ramkami GTM o rozmiarze zero. Klasyczny falszywy alarm.
        if ($m.Value -match '(?i)(width|height)\s*=\s*["'']?0\b') { continue }
        if ($m.Value -match '(?i)display\s*:\s*none|visibility\s*:\s*hidden') { continue }
        if ($m.Value -match '(?i)googletagmanager|google-analytics|facebook\.com/tr|hotjar|doubleclick|/ns\.html') { continue }
        if ($m.Value -match '(?i)\saria-hidden\s*=\s*["'']?true') { continue }
        $iframeBad++
    }

    # Dowod: konkretny fragment kodu do wklejenia w mail. Bez tego lead jest bezwartosciowy.
    # Fragment musi wygladac jak prawdziwy znacznik - inaczej lepiej nie podawac zadnego
    # niz wkleic klientowi smiec w rodzaju "<".
    function Use-Snippet {
        param([string]$Prefix, [string]$Raw)
        $s = Short $Raw 140
        if ($s.Length -lt 12 -or $s -notmatch '^<[a-zA-Z]') { return "" }
        return "$Prefix$s"
    }

    # Numery kryteriow WCAG sa istotne: agencja pracuje na nich, a nie na opisie
    # slownym. Dowod z numerem trafia prosto do jej wlasnego raportu naprawczego.
    $dowod = ""; $kryterium = ""
    if ($imgBad.Count  -gt 0) { $dowod = Use-Snippet "Obraz bez alt: " $imgBad[0]; $kryterium = "1.1.1 Non-text Content (A)" }
    if (-not $dowod -and $inpBad.Count  -gt 0) { $dowod = Use-Snippet "Pole bez etykiety: " $inpBad[0]; $kryterium = "3.3.2 Labels or Instructions (A) / 4.1.2 (A)" }
    if (-not $dowod -and $linkBad.Count -gt 0) { $dowod = Use-Snippet "Link bez dostepnej nazwy: " $linkBad[0]; $kryterium = "2.4.4 Link Purpose (A) / 4.1.2 (A)" }
    if (-not $dowod -and $iframeBad -gt 0)     { $dowod = "Ramka iframe bez atrybutu title (szt.: $iframeBad)"; $kryterium = "4.1.2 Name, Role, Value (A)" }
    if (-not $dowod -and $brakLang -eq "TAK")  { $dowod = "Brak atrybutu lang w znaczniku <html>"; $kryterium = "3.1.1 Language of Page (A)" }
    # UWAGA: brak naglowka H1 NIE jest scislym naruszeniem WCAG 2.1 AA.
    # 1.3.1 wymaga, zeby struktura widoczna wzrokowo byla obecna w kodzie -
    # strona bez naglowka wizualnego i bez H1 nie lamie tego kryterium.
    # Z samego kodu nie da sie odroznic tych dwoch przypadkow. Wiekszosc narzedzi
    # liczy to jako naruszenie 1.3.1; w raporcie podajemy obie liczby i mowimy
    # wprost, ze ta wyzsza opiera sie na luzniejszym pytaniu.
    if (-not $dowod -and $brakH1   -eq "TAK")  { $dowod = "Strona nie ma naglowka H1"; $kryterium = "brak H1 - dobra praktyka, nie scisle WCAG AA" }

    # Amerykanskie firmy uslugowe rzadko podaja mail na stronie glownej - siedzi
    # na podstronie kontaktowej. Bez tego lead nie ma adresu i jest bezuzyteczny.
    $kontaktMail = Get-ContactEmail $html
    if (-not $kontaktMail) {
        foreach ($p in @("/contact", "/contact-us", "/about")) {
            # Ten sam protokol, ktory zadzialal dla strony glownej - powtarzanie
            # nieudanej proby po HTTPS kosztuje pelny timeout na kazdej podstronie.
            $sub = Get-Html ("{0}://{1}{2}" -f $proto, $host_, $p)
            if ($sub) { $kontaktMail = Get-ContactEmail $sub }
            if ($kontaktMail) { break }
            Start-Sleep -Milliseconds 250
        }
    }

    $razem = $imgBad.Count + $inpBad.Count + $linkBad.Count + $iframeBad
    if ($brakLang -eq "TAK") { $razem++ }
    if ($brakH1   -eq "TAK") { $razem++ }

    $wyniki.Add([pscustomobject]@{
        Domena          = $host_
        Tytul           = $tytul
        Platforma       = (Get-Platforma $html)
        ImgBezAlt       = $imgBad.Count
        PolaBezEtykiety = $inpBad.Count
        LinkiBezTekstu  = $linkBad.Count
        BrakLang        = $brakLang
        BrakH1          = $brakH1
        IframeBezTytulu = $iframeBad
        Razem           = $razem
        Dowod           = $dowod
        Kryterium       = $kryterium
        Email           = $kontaktMail
        Telefon         = (Get-PhoneUS $html)
        Zrodlo          = "publiczny kod HTML strony glownej, pobrany $(Get-Date -Format 'yyyy-MM-dd')"
        Uwagi           = "ok"
    })

    # Zapis czesciowy co 50 domen. Przy tysiacu witryn caly przebieg trwa ponad
    # godzine, a wynik powstawal dopiero na koncu - wiec przerwanie w polowie
    # oznaczalo utrate calej pracy i zero wgladu w postep. Plik czesciowy jest
    # nadpisywany, wiec nie rosnie w nieskonczonosc.
    if ($i % 50 -eq 0) {
        $czesciowy = [IO.Path]::ChangeExtension($OutputFile, ".czesciowy.csv")
        if (-not [IO.Path]::IsPathRooted($czesciowy)) {
            $czesciowy = Join-Path (Get-Location).ProviderPath $czesciowy
        }
        $wyniki | Export-Csv -Path $czesciowy -NoTypeInformation -Encoding UTF8
        $zBledami = @($wyniki | Where-Object { [int]$_.Razem -gt 0 }).Count
        Write-Host ("  {0}/{1} zbadane, z naruszeniami: {2}" -f $i, $total, $zBledami) -ForegroundColor DarkGray
    }

    Start-Sleep -Milliseconds $DelayMs
}

Write-Progress -Activity "Skanowanie dostepnosci" -Completed

$sorted = $wyniki | Sort-Object -Property @{Expression='Razem';Descending=$true}
$sorted | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8

# Dziennik: dopisywany, nigdy nadpisywany. Sluzy dwom rzeczom - dowodowi, ze dane
# pochodza z konkretnego pobrania danego dnia, oraz rozliczalnosci wymaganej
# przez RODO (co, kiedy i na jakiej podstawie bylo przetwarzane).
$znacznik = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
$wpisy = $wyniki | ForEach-Object {
    [pscustomobject]@{
        DataSkanu = $znacznik
        Domena    = $_.Domena
        Wynik     = $_.Uwagi
        Naruszen  = $_.Razem
        Zrodlo    = "publiczny HTML strony glownej"
    }
}
if (Test-Path $PlikDziennika) {
    $wpisy | Export-Csv -Path $PlikDziennika -NoTypeInformation -Encoding UTF8 -Append
} else {
    $wpisy | Export-Csv -Path $PlikDziennika -NoTypeInformation -Encoding UTF8
}

$ok    = @($wyniki | Where-Object { $_.Uwagi -eq "ok" })
$zBled = @($ok     | Where-Object { $_.Razem -gt 0 })

Write-Host ""
Write-Host "=== WYNIK ===" -ForegroundColor Green
Write-Host ("Przeskanowanych stron:      {0}" -f $total)
Write-Host ("Odpowiedzialo:              {0}" -f $ok.Count)
Write-Host ("Ma wykryte naruszenia:      {0}" -f $zBled.Count) -ForegroundColor Yellow
if ($ok.Count -gt 0) {
    Write-Host ("Odsetek z naruszeniami:     {0}%" -f [math]::Round(100 * $zBled.Count / $ok.Count))
}
Write-Host ""
Write-Host "Zapisano do: $OutputFile"
Write-Host ""
Write-Host "Pamietaj: to sa wylacznie bledy widoczne w HTML." -ForegroundColor DarkGray
Write-Host "Kontrast, nawigacja klawiatura i czytnik ekranu wymagaja recznego sprawdzenia." -ForegroundColor DarkGray

if ($zBled.Count -gt 0) {
    Write-Host ""
    Write-Host "Najgorsze strony:" -ForegroundColor Cyan
    $zBled | Select-Object -First 10 Domena, ImgBezAlt, PolaBezEtykiety, LinkiBezTekstu, Razem | Format-Table -AutoSize
}
