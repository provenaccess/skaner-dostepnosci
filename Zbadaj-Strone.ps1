# Zbadaj-Strone.ps1
#
# Ocenia strone na DRZEWIE DOSTEPNOSCI i zapisuje, CZYM ta strona byla.
#
# ------------------------------------------------------------------ dlaczego
#
# 8 sierpnia 2026 popelnilismy ten sam blad trzy razy w ciagu jednego dnia:
# zapisalismy brak wyniku jako wynik.
#
#   1. Skaner czytal surowy HTML. Strony w React oddaja pusta skorupe, wiec
#      202 dzialajace witryny dostaly werdykt "praktycznie pusta".
#   2. Pierwsza wersja renderowania meldowala "ok" dla stron, ktore sie nie
#      wczytaly, i zapisywala zero naruszen jako wynik badania.
#   3. Dwanascie "odzyskanych" stron okazalo sie WLASNA STRONA BLEDU EDGE
#      ("Blad prywatnosci" przy zlym certyfikacie). Zmierzylismy komunikat
#      o bledzie i policzylismy go jako tresc restauracji.
#
# Wspolna przyczyna: mierzylismy strone, nie wiedzac, czym ona jest.
#
# Ten skrypt zapisuje przy kazdej witrynie kod odpowiedzi HTTP, adres koncowy
# i jawny werdykt. Zadna liczba nie trafia do statystyk bez tych trzech rzeczy.
#
# ------------------------------------------------------------------ jak dziala
#
# Pyta przegladarke o gotowe drzewo dostepnosci - to, co dostaje czytnik
# ekranu. Nazwy elementow sa juz wyliczone (aria-labelledby, etykieta, alt,
# title), a elementy ukryte oznaczone jako "ignored" i pomijane, bo nie sa
# bariera dla nikogo.
#
# Uzycie:
#   .\Zbadaj-Strone.ps1 -Domena neshfresh.com
#   .\Zbadaj-Strone.ps1 -InputFile lista.txt -OutputFile wynik.csv -Port 9240
#
# UWAGA: plik musi byc czysto ASCII (PowerShell 5.1 czyta skrypty jako ANSI).

param(
    [string]$Domena,
    [string]$InputFile,
    [string]$OutputFile = "zbadane.csv",
    [int]$Port = 9240,
    [int]$TimeoutSec = 30,
    [int]$ZapisCo = 20,
    [int]$Ponowien = 2,
    [int]$RestartCo = 100,
    [int]$MinPamieciMB = 600,
    [switch]$BezZdejmowaniaNakladek
)

$ErrorActionPreference = "Stop"
$ci = [System.Globalization.CultureInfo]::InvariantCulture

$lista = @()
if ($Domena) { $lista = @($Domena) }
elseif ($InputFile) {
    if (-not (Test-Path $InputFile)) { Write-Host "Nie ma pliku: $InputFile" -ForegroundColor Red; exit 1 }
    $lista = @(Get-Content $InputFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" -and $_ -notmatch '^#' })
}
else { Write-Host "Podaj -Domena albo -InputFile." -ForegroundColor Red; exit 1 }
Write-Host ("Do zbadania: {0}" -f $lista.Count)

$edge = @(
    "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    "C:\Program Files\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $edge) { Write-Host "Nie znaleziono Edge." -ForegroundColor Red; exit 1 }

$profil = Join-Path $env:TEMP ("edge-ax-" + $Port)
$script:aktualnyProfil = $profil

# Sprzata WSZYSTKIE profile tego portu - takze te z wczesniejszych restartow,
# bo kazdy restart tworzy nowy katalog (edge-ax-9321-1, -2, -3 ...).
function Posprzataj {
    param([string]$BazaProfilu)
    for ($i = 1; $i -le 4; $i++) {
        $moje = @(Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
                  Where-Object { $_.CommandLine -like ("*" + $BazaProfilu + "*") })
        if ($moje.Count -eq 0) { break }
        foreach ($p in $moje) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 600
    }
}

# Szablon, nie gotowy lancuch - {0} to port, {1} to katalog profilu, ktory
# przy kazdym restarcie jest inny.
$szablonParametrow = '--headless=new --disable-gpu --no-sandbox --mute-audio ' +
                     '--remote-debugging-port={0} --remote-allow-origins=* ' +
                     '--disable-extensions --no-first-run --no-default-browser-check ' +
                     '--disable-background-networking --window-size=1280,900 ' +
                     '--user-data-dir="{1}" about:blank'
# Maszyna ma 7 GB. 8 sierpnia trzy przegladarki padly rownoczesnie z braku
# pamieci i zginelo 650 pomiarow - skrypt spokojnie zapisywal potem blad przy
# kazdej kolejnej domenie przez godzine. Pamiec Edge rosnie przez caly przebieg,
# nawet gdy karty sa zamykane. Stad restart co RestartCo witryn oraz twardy prog
# wolnej pamieci, ponizej ktorego konczymy sami, zamiast czekac na system.
# Kazdy start dostaje SWOJ katalog profilu. Przy ponownym uzyciu tego samego
# katalogu zaraz po zamknieciu Edge nowa instancja nie wstaje - katalog jest
# jeszcze zablokowany przez zamykane procesy. Na tym poleglo zadanie dok-2
# przy restarcie po 200 witrynach, majac 1857 MB wolnej pamieci.
$script:nrProfilu = 0
function UruchomPrzegladarke {
    param([string]$Exe, [string]$SzablonParametrow, [int]$Port, [string]$BazaProfilu)
    for ($proba = 1; $proba -le 3; $proba++) {
        $script:nrProfilu++
        $script:aktualnyProfil = ("{0}-{1}" -f $BazaProfilu, $script:nrProfilu)
        $par = $SzablonParametrow -f $Port, $script:aktualnyProfil
        Start-Process -FilePath $Exe -ArgumentList $par -WindowStyle Hidden | Out-Null
        for ($i = 0; $i -lt 30; $i++) {
            Start-Sleep -Milliseconds 500
            try { Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/version" -f $Port) -TimeoutSec 3 | Out-Null; return $true } catch { }
        }
        Write-Host ("      [proba {0} startu przegladarki nieudana]" -f $proba) -ForegroundColor DarkYellow
        Start-Sleep -Seconds 3
    }
    return $false
}
function WolnaPamiecMB {
    try { return [int]((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB) } catch { return 99999 }
}

if (-not (UruchomPrzegladarke $edge $szablonParametrow $Port $profil)) {
    Write-Host "Edge nie odpowiedzial." -ForegroundColor Red; Posprzataj $profil; exit 1
}
Write-Host ("Edge uruchomiony na porcie {0}, wolna pamiec {1:N0} MB" -f $Port, (WolnaPamiecMB))

function Polacz {
    param([string]$Url, [int]$Port)
    $k = New-Object System.Net.WebSockets.ClientWebSocket
    $k.Options.SetRequestHeader("Origin", ("http://127.0.0.1:{0}" -f $Port))
    try {
        $z = $k.ConnectAsync([Uri]$Url, [System.Threading.CancellationToken]::None)
        if (-not $z.Wait(10000)) { $k.Dispose(); return $null }
    } catch { try { $k.Dispose() } catch { }; return $null }
    if ($k.State -ne 'Open') { $k.Dispose(); return $null }
    return $k
}
function Wyslij {
    param($K, $Obiekt)
    if ($null -eq $K -or $K.State -ne 'Open') { return $false }
    try {
        $bajty = [System.Text.Encoding]::UTF8.GetBytes(($Obiekt | ConvertTo-Json -Compress -Depth 12))
        $seg = New-Object System.ArraySegment[byte] -ArgumentList (, $bajty)
        return $K.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [System.Threading.CancellationToken]::None).Wait(10000)
    } catch { return $false }
}
function Odbierz {
    param($K, [int]$Ms = 20000)
    if ($null -eq $K -or $K.State -ne 'Open') { return $null }
    $bufor = New-Object byte[] 2097152
    $sb = New-Object System.Text.StringBuilder
    try {
        do {
            $seg = New-Object System.ArraySegment[byte] -ArgumentList (, $bufor)
            $z = $K.ReceiveAsync($seg, [System.Threading.CancellationToken]::None)
            if (-not $z.Wait($Ms)) { return $null }
            [void]$sb.Append([System.Text.Encoding]::UTF8.GetString($bufor, 0, $z.Result.Count))
        } while (-not $z.Result.EndOfMessage)
    } catch { return $null }
    return $sb.ToString()
}
function CzekajNa {
    param($K, [int]$Id, [int]$Ms = 25000, [int]$Prob = 400)
    for ($i = 0; $i -lt $Prob; $i++) {
        $w = Odbierz $K $Ms
        if ($null -eq $w) { return $null }
        if ($w -match ('"id":' + $Id + '[,}]')) { return $w }
    }
    return $null
}
# Zwraca czesc rejestrowalna adresu, zeby przekierowanie z www.x.com na x.com
# nie bylo raportowane jako przejscie na obca domene.
function Rdzen {
    param([string]$Host_)
    $h = ([string]$Host_).ToLower() -replace '^www\.', ''
    return $h
}

$skryptDrobiazgi = @'
(function(){try{
 var r={lang:(document.documentElement.getAttribute('lang')||''),
        tytul:(document.title||''),
        adres:(document.location?document.location.href:''),
        h1:document.querySelectorAll('h1').length,
        ramek:document.querySelectorAll('iframe').length,
        ramekBezTytulu:0,znakow:0,wezlowDom:document.querySelectorAll('*').length};
 var f=document.querySelectorAll('iframe');
 for(var i=0;i<f.length;i++){ if(!(f[i].getAttribute('title')||'').trim()){ r.ramekBezTytulu++; } }
 r.znakow=(document.body?(document.body.innerText||''):'').replace(/\s+/g,' ').trim().length;
 return JSON.stringify(r);
}catch(e){return JSON.stringify({blad:String(e)});}})()
'@

# Neutralizuje nakladki, ktore zaslaniaja strone: banery cookies, okna modalne,
# prosby o lokalizacje. Robi to WYLACZNIE w naszej przegladarce - usuwa element
# z lokalnego drzewa dokumentu. Nie klika "Akceptuj", nie wysyla zadnego
# zadania, niczego nie potwierdza w cudzym imieniu.
#
# Dlaczego to konieczne: gdy okno modalne jest otwarte, przegladarka slusznie
# oznacza cala strone pod nim jako niedostepna dla czytnika ekranu. Na
# neshfresh.com dawalo to 1054 wezly ignorowane z 1127 - mierzylismy baner
# o ciasteczkach zamiast restauracji.
$skryptZdejmijNakladki = @'
(function(){try{
 var usuniete=0, bylDialog=0;
 var sel=['[role=dialog]','[role=alertdialog]','[aria-modal=true]','dialog[open]'];
 for(var s=0;s<sel.length;s++){
   var w=document.querySelectorAll(sel[s]);
   for(var i=0;i<w.length;i++){ bylDialog++; if(w[i].parentNode){ w[i].parentNode.removeChild(w[i]); usuniete++; } }
 }
 // Nakladki bez roli: element na caly ekran, przyklejony, z wysokim z-index.
 var wsz=document.body?document.body.querySelectorAll('div,section,aside'):[];
 for(var i=0;i<wsz.length && i<4000;i++){
   var e=wsz[i]; if(!e.parentNode){ continue; }
   var st=window.getComputedStyle(e);
   if((st.position==='fixed'||st.position==='sticky')&&parseInt(st.zIndex||'0',10)>=1000){
     var r=e.getBoundingClientRect();
     if(r.width>=window.innerWidth*0.6 && r.height>=window.innerHeight*0.3){
       e.parentNode.removeChild(e); usuniete++;
     }
   }
 }
 // Po zdjeciu nakladki trzeba oddac dostepnosc reszcie strony.
 var ukryte=document.querySelectorAll('[aria-hidden="true"]');
 for(var i=0;i<ukryte.length;i++){ ukryte[i].removeAttribute('aria-hidden'); }
 var inertne=document.querySelectorAll('[inert]');
 for(var i=0;i<inertne.length;i++){ inertne[i].removeAttribute('inert'); }
 if(document.body){ document.body.style.overflow=''; }
 if(document.documentElement){ document.documentElement.style.overflow=''; }
 return JSON.stringify({usuniete:usuniete,bylDialog:bylDialog});
}catch(e){return JSON.stringify({usuniete:0,bylDialog:0,blad:String(e)});}})()
'@

$roleObrazek  = @('image', 'img', 'graphics-document', 'graphics-symbol')
$roleLink     = @('link')
$rolePole     = @('textbox', 'combobox', 'listbox', 'checkbox', 'radio', 'slider',
                  'spinbutton', 'searchbox', 'switch', 'menuitemcheckbox', 'menuitemradio')
$rolePrzycisk = @('button')

# Tytuly, ktorymi przegladarka opisuje WLASNE strony bledu. Zadna z nich nie
# jest trescia badanej witryny. Lista polska i angielska, bo Edge tlumaczy je
# na jezyk systemu.
$tytulyBledu = @(
    'blad prywatnosci', 'privacy error', 'access denied', 'forbidden',
    'nie mozna uzyskac dostepu do tej witryny', 'this site can', 'site cannot be reached',
    'nie znaleziono strony', 'page not found', '404 not found', 'server error',
    'blad serwera', 'brak polaczenia z internetem', 'no internet'
)

$wyniki = New-Object System.Collections.Generic.List[object]
$licznik = 0
$start = Get-Date

function ZbadajJedna {
    param([string]$Dom, [int]$Port, [int]$TimeoutSec)

    $rek = [ordered]@{
        Domena = $Dom; Werdykt = "blad"; KodHttp = ""; AdresKoncowy = ""
        Tytul = ""; Znakow = 0; WezlowDom = 0
        Obrazkow = 0; ObrazkiBezNazwy = 0
        Linkow = 0; LinkiBezNazwy = 0
        Pol = 0; PolaBezNazwy = 0
        Przyciskow = 0; PrzyciskiBezNazwy = 0
        Ramek = 0; RamkiBezTytulu = 0
        BrakLang = ""; BrakH1 = ""
        WezlowAx = 0; WezlowPominietych = 0
        Nakladek = 0; BylModal = ""
        Razem = 0; Uwaga = ""
    }
    $karta = $null; $k = $null
    try {
        $karta = Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/new?url=about:blank" -f $Port) -Method Put -TimeoutSec 10
        $k = Polacz $karta.webSocketDebuggerUrl $Port
        if ($null -eq $k) { throw "brak polaczenia WebSocket" }

        [void](Wyslij $k @{ id = 1; method = "Page.enable" })
        [void](CzekajNa $k 1 8000 10)
        [void](Wyslij $k @{ id = 9; method = "Network.enable" })
        [void](CzekajNa $k 9 8000 10)

        [void](Wyslij $k @{ id = 2; method = "Page.navigate"; params = @{ url = ("https://" + $Dom) } })

        # Jedna petla obsluguje wszystko: odpowiedz na nawigacje, kod HTTP
        # dokumentu glownego i zdarzenie zakonczenia ladowania.
        $kodHttp = ""; $adresOdp = ""; $bladNawigacji = ""; $zaladowane = $false
        $koniec = (Get-Date).AddSeconds($TimeoutSec)
        while ((Get-Date) -lt $koniec) {
            $w = Odbierz $k 6000
            if ($null -eq $w) { break }
            if ($w -match '"id":2[,}]') {
                try {
                    $o = ($w | ConvertFrom-Json).result
                    if ($o.errorText) { $bladNawigacji = [string]$o.errorText }
                } catch { }
            }
            if ($kodHttp -eq "" -and $w -match '"Network\.responseReceived"' -and $w -match '"type":"Document"') {
                try {
                    $o = ($w | ConvertFrom-Json).params
                    if ($o.type -eq 'Document') {
                        $kodHttp = [string]$o.response.status
                        $adresOdp = [string]$o.response.url
                    }
                } catch { }
            }
            if ($w -match '"Page\.loadEventFired"') { $zaladowane = $true; break }
        }

        if ($bladNawigacji -ne "") {
            $rek.Werdykt = "blad nawigacji"
            $rek.Uwaga = $bladNawigacji
            return $rek
        }

        # Kod HTTP mamy, wiec wylaczamy nasluch sieci. Przy wlaczonym Network
        # przegladarka zglasza kazdy pobrany plik z osobna - przy stronie z setka
        # obrazkow to setki zdarzen, w ktorych ginie odpowiedz, na ktora czekamy.
        # Bez tego trzy z pieciu testowych stron konczylo sie "brakiem odpowiedzi".
        [void](Wyslij $k @{ id = 10; method = "Network.disable" })
        [void](CzekajNa $k 10 8000 300)

        Start-Sleep -Seconds 3

        [void](Wyslij $k @{ id = 3; method = "Runtime.evaluate"; params = @{ expression = $skryptDrobiazgi; returnByValue = $true } })
        $w = CzekajNa $k 3 20000 12
        if ($null -eq $w) { throw "brak odpowiedzi na Runtime.evaluate" }
        $d = ($w | ConvertFrom-Json).result.result.value | ConvertFrom-Json
        if ($d.blad) { throw ("blad w przegladarce: " + $d.blad) }

        $rek.KodHttp      = $kodHttp
        $rek.AdresKoncowy = $d.adres
        $rek.Tytul        = $d.tytul
        $rek.Znakow       = $d.znakow
        $rek.WezlowDom    = $d.wezlowDom
        $rek.Ramek        = $d.ramek
        $rek.RamkiBezTytulu = $d.ramekBezTytulu
        if ($d.lang) { $rek.BrakLang = "nie" } else { $rek.BrakLang = "TAK" }
        if ($d.h1 -gt 0) { $rek.BrakH1 = "nie" } else { $rek.BrakH1 = "TAK" }

        # ---------------------------------------------------- kontrole wstepne
        # Kazda z nich odpowiada bledowi, ktory naprawde popelnilismy.

        # 1. Strona bledu samej przegladarki. Zlapala nas 12 razy.
        $tytulMaly = ([string]$d.tytul).Trim().ToLower()
        foreach ($tb in $tytulyBledu) {
            if ($tytulMaly -like ("*" + $tb + "*")) {
                $rek.Werdykt = "strona bledu przegladarki"
                $rek.Uwaga = $d.tytul
                return $rek
            }
        }
        if (([string]$d.adres) -like "chrome-error*") {
            $rek.Werdykt = "strona bledu przegladarki"; $rek.Uwaga = $d.adres; return $rek
        }

        # 2. Strona sie nie wczytala. Zlapalo nas przy pierwszym tescie.
        if ($tytulMaly -eq "" -and [int]$d.znakow -eq 0) {
            throw "strona sie nie zaladowala (brak tytulu i zero tekstu)"
        }

        # 3. Kod HTTP inny niz sukces.
        if ($kodHttp -ne "" -and ([int]$kodHttp -lt 200 -or [int]$kodHttp -ge 400)) {
            $rek.Werdykt = ("blad HTTP " + $kodHttp); return $rek
        }

        # 4. Przekierowanie na inna domene - domena moze byc sprzedana.
        try {
            $hostKoncowy = ([Uri]$d.adres).Host
            if ((Rdzen $hostKoncowy) -ne (Rdzen $Dom)) {
                $rek.Werdykt = "przekierowanie na inna domene"
                $rek.Uwaga = $hostKoncowy
                return $rek
            }
        } catch { }

        # 5. Strona parkingowa: tytul rowny nazwie domeny, znikoma tresc,
        #    brak obrazkow. Trafily nas trzy takie o identycznym wygladzie.
        if ((Rdzen $tytulMaly) -eq (Rdzen $Dom) -and [int]$d.znakow -lt 400 -and [int]$d.wezlowDom -lt 60) {
            $rek.Werdykt = "strona parkingowa"; return $rek
        }

        # ------------------------------------------- zdjecie nakladek i banerow
        # Przelacznik -BezZdejmowaniaNakladek sluzy do JEDNEGO celu: zmierzyc te
        # same witryny dwa razy i sprawdzic, czy zdejmowanie nakladek czegos nie
        # ukrywa. Jared Smith z WebAIM zwrocil uwage, ze formularze restauracji
        # czesto siedza wlasnie w oknach wywolywanych przez uzytkownika.
        # Do normalnych pomiarow NIE uzywac - bez zdejmowania mierzy sie baner
        # o ciasteczkach zamiast strony.
        if ($BezZdejmowaniaNakladek) { $rek.BylModal = "nie sprawdzano"; $rek.Nakladek = -1 }
        else {
        [void](Wyslij $k @{ id = 6; method = "Runtime.evaluate"; params = @{ expression = $skryptZdejmijNakladki; returnByValue = $true } })
        $w = CzekajNa $k 6 20000 400
        if ($w) {
            try {
                $nk = ($w | ConvertFrom-Json).result.result.value | ConvertFrom-Json
                $rek.Nakladek = [int]$nk.usuniete
                if ([int]$nk.bylDialog -gt 0) { $rek.BylModal = "TAK" } else { $rek.BylModal = "nie" }
            } catch { }
        }
        Start-Sleep -Milliseconds 800

        # Tresc mierzymy PO zdjeciu nakladek - dopiero teraz widac strone.
        [void](Wyslij $k @{ id = 7; method = "Runtime.evaluate"; params = @{ expression = $skryptDrobiazgi; returnByValue = $true } })
        $w = CzekajNa $k 7 20000 400
        if ($w) {
            try {
                $d2 = ($w | ConvertFrom-Json).result.result.value | ConvertFrom-Json
                if (-not $d2.blad) {
                    $rek.Znakow = $d2.znakow
                    $rek.WezlowDom = $d2.wezlowDom
                    $rek.Ramek = $d2.ramek
                    $rek.RamkiBezTytulu = $d2.ramekBezTytulu
                }
            } catch { }
        }
        }

        # ------------------------------------------------- drzewo dostepnosci
        [void](Wyslij $k @{ id = 4; method = "Accessibility.enable" })
        [void](CzekajNa $k 4 10000 10)
        [void](Wyslij $k @{ id = 5; method = "Accessibility.getFullAXTree" })
        $w = CzekajNa $k 5 45000 20
        if ($null -eq $w) { throw "brak odpowiedzi na getFullAXTree" }
        $drzewo = ($w | ConvertFrom-Json).result.nodes
        if ($null -eq $drzewo) { throw "puste drzewo dostepnosci" }

        $rek.WezlowAx = @($drzewo).Count
        foreach ($n in $drzewo) {
            if ($n.ignored) { $rek.WezlowPominietych++; continue }
            $rola = ""
            if ($n.role -and $n.role.value) { $rola = [string]$n.role.value }
            $nazwa = ""
            if ($n.name -and $n.name.value) { $nazwa = ([string]$n.name.value).Trim() }
            $pusta = ($nazwa -eq "")
            if ($roleObrazek -contains $rola)      { $rek.Obrazkow++;   if ($pusta) { $rek.ObrazkiBezNazwy++ } }
            elseif ($roleLink -contains $rola)     { $rek.Linkow++;     if ($pusta) { $rek.LinkiBezNazwy++ } }
            elseif ($rolePole -contains $rola)     { $rek.Pol++;        if ($pusta) { $rek.PolaBezNazwy++ } }
            elseif ($rolePrzycisk -contains $rola) { $rek.Przyciskow++; if ($pusta) { $rek.PrzyciskiBezNazwy++ } }
        }

        $suma = $rek.ObrazkiBezNazwy + $rek.LinkiBezNazwy + $rek.PolaBezNazwy + $rek.PrzyciskiBezNazwy + $rek.RamkiBezTytulu
        if ($rek.BrakLang -eq "TAK") { $suma++ }
        $rek.Razem = $suma

        if ([int]$d.znakow -lt 200) { $rek.Werdykt = "strona praktycznie pusta" }
        else { $rek.Werdykt = "ok" }
    }
    catch { $rek.Werdykt = ("blad: " + $_.Exception.Message) }
    finally {
        if ($k) { try { $k.Dispose() } catch { } }
        if ($karta -and $karta.id) {
            try { Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/close/{1}" -f $Port, $karta.id) -TimeoutSec 5 | Out-Null } catch { }
        }
    }
    return $rek
}

try {
    foreach ($dom in $lista) {
        $licznik++

        $wolne = WolnaPamiecMB
        if ($wolne -lt $MinPamieciMB) {
            Write-Host ("STOP: wolnej pamieci tylko {0} MB (prog {1} MB)." -f $wolne, $MinPamieciMB) -ForegroundColor Red
            Write-Host ("Przerwano na pozycji {0} z {1}. Wyniki zapisane." -f $licznik, $lista.Count) -ForegroundColor Red
            break
        }
        if ($licznik -gt 1 -and (($licznik - 1) % $RestartCo) -eq 0) {
            Write-Host ("      [restart przegladarki po {0} witrynach, wolne {1} MB]" -f ($licznik - 1), $wolne) -ForegroundColor DarkGray
            Posprzataj $profil
            Start-Sleep -Seconds 3
            if (-not (UruchomPrzegladarke $edge $szablonParametrow $Port $profil)) {
                Write-Host "Nie udalo sie wznowic przegladarki po trzech probach - przerywam." -ForegroundColor Red
                break
            }
        }

        $rek = $null
        for ($proba = 1; $proba -le $Ponowien; $proba++) {
            $rek = ZbadajJedna $dom $Port $TimeoutSec
            # Ponawiamy tylko bledy techniczne. Werdykt merytoryczny - parkingowa,
            # blad przegladarki, przekierowanie - jest wynikiem, nie awaria.
            if ($rek.Werdykt -notlike "blad:*") { break }
            if ($proba -lt $Ponowien) { Start-Sleep -Seconds 3 }
        }
        $wyniki.Add([pscustomobject]$rek)

        if ($rek.Werdykt -eq "ok") {
            Write-Host ("{0,5}/{1}  {2,-32} HTTP {3,-3} {4,6} znakow  naruszen {5}" -f
                $licznik, $lista.Count, $dom, $rek.KodHttp, $rek.Znakow, $rek.Razem)
        } else {
            Write-Host ("{0,5}/{1}  {2,-32} {3} {4}" -f $licznik, $lista.Count, $dom, $rek.Werdykt, $rek.Uwaga) -ForegroundColor DarkYellow
        }

        if ($licznik % $ZapisCo -eq 0) {
            $wyniki | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8
            Write-Host ("      [zapisano {0}]" -f $wyniki.Count) -ForegroundColor DarkGray
        }
    }
}
finally {
    $wyniki | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8
    Posprzataj $profil
}

$czas = (Get-Date) - $start
Write-Host ""
Write-Host "=== WERDYKTY ==="
$wyniki | Group-Object Werdykt | Sort-Object Count -Descending | ForEach-Object {
    Write-Host ("  {0,-44} {1,5}" -f $_.Name, $_.Count)
}
$ok = @($wyniki | Where-Object { $_.Werdykt -eq "ok" })
if ($ok.Count -gt 0) {
    $zle = @($ok | Where-Object { [int]$_.Razem -gt 0 })
    Write-Host ""
    Write-Host ("  Badanych stron: {0}" -f $ok.Count)
    Write-Host ("  Z naruszeniami: {0} = {1}%" -f $zle.Count,
        ([math]::Round(100 * $zle.Count / $ok.Count, 1)).ToString($ci))
}
Write-Host ""
Write-Host ("Zapisano: {0}" -f (Resolve-Path $OutputFile).Path)
Write-Host ("Czas: {0:hh\:mm\:ss}" -f $czas)
