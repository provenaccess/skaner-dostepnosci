# Sprawdz-Axe.ps1
#
# Sprawdza NASZ pomiar cudzym silnikiem.
#
# Bierze witryny, ktore juz zmierzylismy, otwiera je tak samo jak
# Zbadaj-Strone.ps1 (renderowanie, zdjecie nakladek), po czym wstrzykuje
# axe-core firmy Deque i pyta JEGO o naruszenia WCAG 2.1 AA.
#
# Po co: zeby liczba w raporcie nie opierala sie na tym, ze ktos wierzy
# w moj kod. Axe jest silnikiem, ktorego uzywa wiekszosc zawodowych narzedzi
# w tej branzy. Jesli agencja sprawdzi nas u siebie, zobaczy wlasnie jego wynik.
#
# Trzy pytania, na ktore to odpowiada:
#   1. Czy tam, gdzie MY widzimy naruszenie, axe tez je widzi
#   2. Czy axe znajduje cos, czego my nie widzimy
#   3. Czy odsetek stron z naruszeniami wychodzi podobny
#
# UWAGA: plik musi byc czysto ASCII (PowerShell 5.1 czyta skrypty jako ANSI).

param(
    [Parameter(Mandatory=$true)][string]$InputFile,
    [string]$OutputFile = "axe-porownanie.csv",
    [string]$PlikAxe = "axe.min.js",
    [int]$Port = 9270,
    [int]$TimeoutSec = 35,
    [int]$RestartCo = 100,
    [int]$MinPamieciMB = 700,
    [int]$ZapisCo = 20
)

$ErrorActionPreference = "Stop"
$ci = [System.Globalization.CultureInfo]::InvariantCulture

if (-not (Test-Path $PlikAxe)) { Write-Host "Brak $PlikAxe" -ForegroundColor Red; exit 1 }
$zrodloAxe = Get-Content $PlikAxe -Raw -Encoding UTF8
Write-Host ("axe wczytany: {0:N0} znakow" -f $zrodloAxe.Length)

# UWAGA NA CONVERTTO-JSON.
# ConvertTo-Json w PowerShellu 5.1 na lancuchu tej dlugosci NIE KONCZY PRACY.
# Mierzone: siedem minut bez wyniku, przy zerowym uzyciu procesora po starcie.
# Wyglada to jak zawieszona siec albo zawieszona przegladarka i kosztowalo mnie
# dwa bledne rozpoznania. Reczne zlozenie tego samego JSON-a trwa 0,28 sekundy.
$znakiEsc = $zrodloAxe.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t')
$jsonAxe = '{"id":4,"method":"Runtime.evaluate","params":{"expression":"' + $znakiEsc + '","returnByValue":false}}'
try {
    $kontrola = $jsonAxe | ConvertFrom-Json
    if ($kontrola.params.expression.Length -ne $zrodloAxe.Length) { throw "dlugosc sie nie zgadza" }
    Write-Host ("JSON z axe zlozony i sprawdzony: {0:N0} bajtow" -f $jsonAxe.Length)
} catch {
    Write-Host ("Nie udalo sie zlozyc poprawnego JSON-a z axe: {0}" -f $_.Exception.Message) -ForegroundColor Red
    exit 1
}

$lista = @(Get-Content $InputFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" -and $_ -notmatch '^#' })
Write-Host ("Do sprawdzenia: {0}" -f $lista.Count)

$edge = @(
    "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    "C:\Program Files\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $edge) { Write-Host "Nie znaleziono Edge." -ForegroundColor Red; exit 1 }

$profil = Join-Path $env:TEMP ("edge-axe-" + $Port)

function Posprzataj {
    param([string]$Profil)
    for ($i = 1; $i -le 4; $i++) {
        $moje = @(Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
                  Where-Object { $_.CommandLine -like ("*" + $Profil + "*") })
        if ($moje.Count -eq 0) { break }
        foreach ($p in $moje) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 600
    }
}

$parametry = ('--headless=new --disable-gpu --no-sandbox --mute-audio ' +
              '--remote-debugging-port={0} --remote-allow-origins=* ' +
              '--disable-extensions --no-first-run --no-default-browser-check ' +
              '--window-size=1280,900 --user-data-dir="{1}" about:blank') -f $Port, $profil

# Maszyna ma 7 GB. 8 sierpnia trzy przegladarki padly rownoczesnie z braku
# pamieci i zginelo 650 pomiarow. Stad dwa zabezpieczenia ponizej: restart
# przegladarki co RestartCo witryn (pamiec Edge rosnie z kazda karta, nawet
# zamykana) oraz twardy prog wolnej pamieci, ponizej ktorego skrypt konczy
# prace sam, zamiast czekac az zrobi to system.
function UruchomPrzegladarke {
    param([string]$Exe, [string]$Parametry, [int]$Port, [string]$Profil)
    Start-Process -FilePath $Exe -ArgumentList $Parametry -WindowStyle Hidden | Out-Null
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Milliseconds 500
        try { Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/version" -f $Port) -TimeoutSec 3 | Out-Null; return $true } catch { }
    }
    return $false
}
function WolnaPamiecMB {
    try { return [int]((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1KB) } catch { return 99999 }
}

if (-not (UruchomPrzegladarke $edge $parametry $Port $profil)) {
    Write-Host "Edge nie odpowiedzial." -ForegroundColor Red; Posprzataj $profil; exit 1
}
Write-Host ("Wolna pamiec na starcie: {0:N0} MB" -f (WolnaPamiecMB))

function Polacz {
    param([string]$Url, [int]$Port)
    $k = New-Object System.Net.WebSockets.ClientWebSocket
    $k.Options.SetRequestHeader("Origin", ("http://127.0.0.1:{0}" -f $Port))
    try { $z = $k.ConnectAsync([Uri]$Url, [System.Threading.CancellationToken]::None); if (-not $z.Wait(10000)) { $k.Dispose(); return $null } }
    catch { try { $k.Dispose() } catch { }; return $null }
    if ($k.State -ne 'Open') { $k.Dispose(); return $null }
    return $k
}
function Wyslij {
    param($K, $Obiekt)
    if ($null -eq $K -or $K.State -ne 'Open') { return $false }
    try {
        $bajty = [System.Text.Encoding]::UTF8.GetBytes(($Obiekt | ConvertTo-Json -Compress -Depth 12))
        $seg = New-Object System.ArraySegment[byte] -ArgumentList (, $bajty)
        return $K.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [System.Threading.CancellationToken]::None).Wait(30000)
    } catch { return $false }
}
function WyslijSurowy {
    param($K, [string]$Json)
    if ($null -eq $K -or $K.State -ne 'Open') { return $false }
    try {
        $bajty = [System.Text.Encoding]::UTF8.GetBytes($Json)
        $seg = New-Object System.ArraySegment[byte] -ArgumentList (, $bajty)
        return $K.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [System.Threading.CancellationToken]::None).Wait(60000)
    } catch { return $false }
}
function Odbierz {
    param($K, [int]$Ms = 25000)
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
    param($K, [int]$Id, [int]$Ms = 30000, [int]$Prob = 400)
    for ($i = 0; $i -lt $Prob; $i++) {
        $w = Odbierz $K $Ms
        if ($null -eq $w) { return $null }
        if ($w -match ('"id":' + $Id + '[,}]')) { return $w }
    }
    return $null
}

# Ta sama neutralizacja nakladek co w Zbadaj-Strone.ps1 - inaczej axe ocenialby
# baner cookies, a my strone pod nim, i porownanie nic by nie znaczylo.
$skryptZdejmijNakladki = @'
(function(){try{
 var usuniete=0;
 var sel=['[role=dialog]','[role=alertdialog]','[aria-modal=true]','dialog[open]'];
 for(var s=0;s<sel.length;s++){
   var w=document.querySelectorAll(sel[s]);
   for(var i=0;i<w.length;i++){ if(w[i].parentNode){ w[i].parentNode.removeChild(w[i]); usuniete++; } }
 }
 var wsz=document.body?document.body.querySelectorAll('div,section,aside'):[];
 for(var i=0;i<wsz.length && i<4000;i++){
   var e=wsz[i]; if(!e.parentNode){ continue; }
   var st=window.getComputedStyle(e);
   if((st.position==='fixed'||st.position==='sticky')&&parseInt(st.zIndex||'0',10)>=1000){
     var r=e.getBoundingClientRect();
     if(r.width>=window.innerWidth*0.6 && r.height>=window.innerHeight*0.3){ e.parentNode.removeChild(e); usuniete++; }
   }
 }
 var uk=document.querySelectorAll('[aria-hidden="true"]');
 for(var i=0;i<uk.length;i++){ uk[i].removeAttribute('aria-hidden'); }
 var inr=document.querySelectorAll('[inert]');
 for(var i=0;i<inr.length;i++){ inr[i].removeAttribute('inert'); }
 if(document.body){ document.body.style.overflow=''; }
 return JSON.stringify({usuniete:usuniete});
}catch(e){return JSON.stringify({usuniete:0});}})()
'@

# Ograniczamy axe do WCAG 2.1 AA, zeby porownanie bylo uczciwe - my tez liczymy
# tylko to. Wynik streszczamy w przegladarce, bo pelny raport axe to megabajty.
$skryptAxe = @'
axe.run(document, {runOnly:{type:'tag',values:['wcag2a','wcag2aa','wcag21a','wcag21aa']}})
  .then(function(r){
    var reg={}, wezlow=0;
    r.violations.forEach(function(v){ reg[v.id]=v.nodes.length; wezlow+=v.nodes.length; });
    // "incomplete" to przypadki, ktorych axe nie rozstrzyga i CELOWO nie zglasza
    // jako naruszen. Bez tej liczby nie wiadomo, ile przemilczal - a to wlasnie
    // tam siedzi roznica miedzy jego ostroznoscia a naszym pomiarem.
    var niep={}, niepWezlow=0;
    r.incomplete.forEach(function(v){ niep[v.id]=v.nodes.length; niepWezlow+=v.nodes.length; });
    return JSON.stringify({regul:r.violations.length, wezlow:wezlow, reguly:reg,
                           niepewnych:r.incomplete.length, niepewnychWezlow:niepWezlow, niepewne:niep,
                           zdanych:r.passes.length});
  })
  .catch(function(e){ return JSON.stringify({blad:String(e)}); })
'@

$wyniki = New-Object System.Collections.Generic.List[object]
$licznik = 0

try {
    foreach ($dom in $lista) {
        $licznik++

        # Straznik pamieci - sprawdzany przed kazda witryna.
        $wolne = WolnaPamiecMB
        if ($wolne -lt $MinPamieciMB) {
            Write-Host ("STOP: wolnej pamieci tylko {0} MB (prog {1} MB)." -f $wolne, $MinPamieciMB) -ForegroundColor Red
            Write-Host ("Przerwano na pozycji {0} z {1}. Wyniki zapisane." -f $licznik, $lista.Count) -ForegroundColor Red
            break
        }

        # Restart przegladarki co RestartCo witryn - inaczej pamiec rosnie
        # przez caly przebieg i konczy sie tak jak 8 sierpnia.
        if ($licznik -gt 1 -and (($licznik - 1) % $RestartCo) -eq 0) {
            Write-Host ("      [restart przegladarki po {0} witrynach, wolne {1} MB]" -f ($licznik - 1), $wolne) -ForegroundColor DarkGray
            Posprzataj $profil
            Start-Sleep -Seconds 2
            if (-not (UruchomPrzegladarke $edge $parametry $Port $profil)) {
                Write-Host "Nie udalo sie wznowic przegladarki - przerywam." -ForegroundColor Red
                break
            }
        }
        $rek = [ordered]@{ Domena = $dom; Stan = "blad"; AxeRegul = 0; AxeWezlow = 0
                           AxeNiepewnych = 0; AxeNiepewnychWezlow = 0; AxeZdanych = 0
                           Nakladek = 0; Szczegoly = ""; Niepewne = "" }
        $karta = $null; $k = $null
        try {
            $karta = Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/new?url=about:blank" -f $Port) -Method Put -TimeoutSec 10
            $k = Polacz $karta.webSocketDebuggerUrl $Port
            if ($null -eq $k) { throw "brak polaczenia" }

            [void](Wyslij $k @{ id = 1; method = "Page.enable" })
            [void](CzekajNa $k 1 8000)
            [void](Wyslij $k @{ id = 2; method = "Page.navigate"; params = @{ url = ("https://" + $dom) } })
            $koniec = (Get-Date).AddSeconds($TimeoutSec)
            while ((Get-Date) -lt $koniec) {
                $w = Odbierz $k 6000
                if ($null -eq $w) { break }
                if ($w -match '"Page\.loadEventFired"') { break }
            }
            Start-Sleep -Seconds 3

            # Wylaczamy nasluch zdarzen strony. Bez tego aplikacja w React sypie
            # zdarzeniami cyklu zycia bez konca, a funkcja czekajaca na nasza
            # odpowiedz przegryza sie przez nie w pentli i nigdy jej nie znajduje.
            # Na tym zawiesil sie pierwszy przebieg: cztery minuty na jednej stronie
            # przy zerowym uzyciu procesora.
            [void](Wyslij $k @{ id = 8; method = "Page.disable" })
            [void](CzekajNa $k 8 8000)

            [void](Wyslij $k @{ id = 3; method = "Runtime.evaluate"; params = @{ expression = $skryptZdejmijNakladki; returnByValue = $true } })
            $w = CzekajNa $k 3 20000
            if ($w) { try { $rek.Nakladek = [int](($w | ConvertFrom-Json).result.result.value | ConvertFrom-Json).usuniete } catch { } }
            Start-Sleep -Milliseconds 800

            # wstrzykniecie silnika - JSON zlozony recznie przy starcie skryptu,
            # bo ConvertTo-Json na tym lancuchu sie zawiesza
            [void](WyslijSurowy $k $jsonAxe)
            $w = CzekajNa $k 4 40000
            if ($null -eq $w) { throw "nie udalo sie wstrzyknac axe" }

            [void](Wyslij $k @{ id = 5; method = "Runtime.evaluate"; params = @{ expression = $skryptAxe; awaitPromise = $true; returnByValue = $true } })
            $w = CzekajNa $k 5 90000
            if ($null -eq $w) { throw "axe nie odpowiedzial" }
            $o = ($w | ConvertFrom-Json).result.result.value
            if ($null -eq $o) { throw "axe zwrocil pustke" }
            $a = $o | ConvertFrom-Json
            if ($a.blad) { throw ("axe: " + $a.blad) }

            $rek.AxeRegul  = $a.regul
            $rek.AxeWezlow = $a.wezlow
            $rek.AxeNiepewnych = $a.niepewnych
            $rek.AxeNiepewnychWezlow = $a.niepewnychWezlow
            $rek.AxeZdanych = $a.zdanych
            $pary = @()
            foreach ($p in $a.reguly.PSObject.Properties) { $pary += ("{0}={1}" -f $p.Name, $p.Value) }
            $rek.Szczegoly = ($pary -join "; ")
            $pary2 = @()
            foreach ($p in $a.niepewne.PSObject.Properties) { $pary2 += ("{0}={1}" -f $p.Name, $p.Value) }
            $rek.Niepewne = ($pary2 -join "; ")
            $rek.Stan = "ok"
        }
        catch { $rek.Stan = ("blad: " + $_.Exception.Message) }
        finally {
            if ($k) { try { $k.Dispose() } catch { } }
            if ($karta -and $karta.id) { try { Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/close/{1}" -f $Port, $karta.id) -TimeoutSec 5 | Out-Null } catch { } }
        }
        $wyniki.Add([pscustomobject]$rek)
        if ($rek.Stan -eq "ok") {
            Write-Host ("{0,4}/{1}  {2,-32} axe: {3,2} regul, {4,4} elementow" -f $licznik, $lista.Count, $dom, $rek.AxeRegul, $rek.AxeWezlow)
        } else {
            Write-Host ("{0,4}/{1}  {2,-32} {3}" -f $licznik, $lista.Count, $dom, $rek.Stan) -ForegroundColor DarkYellow
        }
        if ($licznik % $ZapisCo -eq 0) {
            $wyniki | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8
            Write-Host ("      [zapisano {0}, wolne {1} MB]" -f $wyniki.Count, (WolnaPamiecMB)) -ForegroundColor DarkGray
        }
    }
}
finally {
    $wyniki | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8
    Posprzataj $profil
}

Write-Host ""
$ok = @($wyniki | Where-Object { $_.Stan -eq "ok" })
Write-Host ("Sprawdzonych przez axe: {0} z {1}" -f $ok.Count, $wyniki.Count)
if ($ok.Count -gt 0) {
    $zle = @($ok | Where-Object { [int]$_.AxeRegul -gt 0 })
    Write-Host ("Z naruszeniami wg axe : {0} = {1}%" -f $zle.Count, ([math]::Round(100 * $zle.Count / $ok.Count, 1)).ToString($ci))
}
Write-Host ("Zapisano: {0}" -f (Resolve-Path $OutputFile).Path)
