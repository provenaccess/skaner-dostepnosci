# Pobierz-Wyrenderowane.ps1
#
# Ocenia strony PO uruchomieniu JavaScriptu, przez protokol DevTools w Edge.
#
# Po co: skaner glowny czyta surowy HTML. Strony w React, Vue czy Angularze
# oddaja w surowym HTML pusta skorupe, a cala tresc dokleja dopiero
# przegladarka. Dla nich nasz wynik jest bezwartosciowy - i wlasnie dlatego
# 101 witryn w Chicago i 101 w Toronto dostalo werdykt "praktycznie pusta".
#
# Uzycie:
#   .\Pobierz-Wyrenderowane.ps1 -Domena neshfresh.com
#   .\Pobierz-Wyrenderowane.ps1 -InputFile puste.txt -OutputFile wynik.csv
#
# UWAGA: plik musi byc czysto ASCII (PowerShell 5.1 czyta skrypty jako ANSI).

param(
    [string]$Domena,
    [string]$InputFile,
    [string]$OutputFile = "wyrenderowane.csv",
    [int]$Port = 9222,
    [int]$TimeoutSec = 25,
    [int]$ZapisCo = 20
)

$ErrorActionPreference = "Stop"
$ci = [System.Globalization.CultureInfo]::InvariantCulture

# ---------------------------------------------------------------- lista zadan
$lista = @()
if ($Domena) { $lista = @($Domena) }
elseif ($InputFile) {
    if (-not (Test-Path $InputFile)) { Write-Host "Nie ma pliku: $InputFile" -ForegroundColor Red; exit 1 }
    $lista = @(Get-Content $InputFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" -and $_ -notmatch '^#' })
}
else { Write-Host "Podaj -Domena albo -InputFile." -ForegroundColor Red; exit 1 }
Write-Host ("Do sprawdzenia: {0}" -f $lista.Count)

# ----------------------------------------------------------------- start Edge
$edge = @(
    "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    "C:\Program Files\Microsoft\Edge\Application\msedge.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $edge) { Write-Host "Nie znaleziono Edge." -ForegroundColor Red; exit 1 }

$profil = Join-Path $env:TEMP ("edge-render-" + $Port)
if (Test-Path $profil) { Remove-Item $profil -Recurse -Force -ErrorAction SilentlyContinue }

# --remote-allow-origins=* jest KONIECZNE. Bez niego Edge odrzuca uscisk dloni
# WebSocketa i polaczenie umiera bez sensownego komunikatu.
$parametry = '--headless=new --disable-gpu --no-sandbox --mute-audio ' +
             '--remote-debugging-port={0} --remote-allow-origins=* ' +
             '--disable-extensions --no-first-run --no-default-browser-check ' +
             '--disable-background-networking --user-data-dir="{1}" about:blank'
$parametry = $parametry -f $Port, $profil

$proces = Start-Process -FilePath $edge -ArgumentList $parametry -PassThru -WindowStyle Hidden
Write-Host ("Edge uruchomiony, PID {0}, port {1}" -f $proces.Id, $Port)

$gotowy = $false
for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Milliseconds 500
    try { Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/version" -f $Port) -TimeoutSec 3 | Out-Null; $gotowy = $true; break } catch { }
}
if (-not $gotowy) {
    Write-Host "Edge nie odpowiedzial na porcie diagnostycznym." -ForegroundColor Red
    Stop-Process -Id $proces.Id -Force -ErrorAction SilentlyContinue
    exit 1
}

# ------------------------------------------------------------------- sprzatanie
# Wartownik: cokolwiek sie stanie, procesy Edge maja zniknac. Bez tego zostaja
# po kilkanascie sierot na kazde nieudane uruchomienie.
function Posprzataj {
    param([string]$Profil)
    for ($i = 1; $i -le 3; $i++) {
        $moje = @(Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" -ErrorAction SilentlyContinue |
                  Where-Object { $_.CommandLine -like ("*" + $Profil + "*") })
        if ($moje.Count -eq 0) { break }
        foreach ($p in $moje) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 600
    }
}

# ------------------------------------------------------------------ WebSocket
function Polacz {
    param([string]$Url, [int]$Port)
    $k = New-Object System.Net.WebSockets.ClientWebSocket
    $k.Options.SetRequestHeader("Origin", ("http://127.0.0.1:{0}" -f $Port))
    $zadanie = $k.ConnectAsync([Uri]$Url, [System.Threading.CancellationToken]::None)
    if (-not $zadanie.Wait(10000)) { $k.Dispose(); return $null }
    if ($k.State -ne 'Open') { $k.Dispose(); return $null }
    return $k
}
function Wyslij {
    param($K, $Obiekt)
    if ($null -eq $K -or $K.State -ne 'Open') { return $false }
    $bajty = [System.Text.Encoding]::UTF8.GetBytes(($Obiekt | ConvertTo-Json -Compress -Depth 10))
    $seg = New-Object System.ArraySegment[byte] -ArgumentList (, $bajty)
    try { return $K.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [System.Threading.CancellationToken]::None).Wait(10000) }
    catch { return $false }
}
function Odbierz {
    param($K, [int]$Ms = 15000)
    if ($null -eq $K -or $K.State -ne 'Open') { return $null }
    $bufor = New-Object byte[] 1048576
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

# Kryteria liczone w przegladarce, na zywym drzewie dokumentu. To jest
# dokladniejsze niz wyrazenia regularne na HTML, bo widzi to, co widzi
# czytnik ekranu - lacznie z etykieta w rodzicu i aria-label.
$skryptOceny = @'
(function(){
 try{
  var r={img:0,imgZle:0,link:0,linkZle:0,pole:0,poleZle:0,ramka:0,ramkaZle:0,
         lang:(document.documentElement.getAttribute('lang')||''),
         tytul:(document.title||''),znakow:0,h1:0};
  r.znakow=(document.body?(document.body.innerText||''):'').replace(/\s+/g,' ').trim().length;
  r.h1=document.querySelectorAll('h1').length;
  var im=document.querySelectorAll('img');
  r.img=im.length;
  for(var i=0;i<im.length;i++){ if(!im[i].hasAttribute('alt')){ r.imgZle++; } }
  var a=document.querySelectorAll('a[href]');
  r.link=a.length;
  for(var i=0;i<a.length;i++){
    var e=a[i], t=(e.textContent||'').trim();
    var al=((e.getAttribute('aria-label')||'')+(e.getAttribute('title')||'')).trim();
    var g=e.querySelector('img[alt]'), ga=g?((g.getAttribute('alt')||'').trim()):'';
    if(!t && !al && !ga){ r.linkZle++; }
  }
  var p=document.querySelectorAll('input:not([type=hidden]):not([type=submit]):not([type=button]):not([type=reset]),select,textarea');
  r.pole=p.length;
  for(var i=0;i<p.length;i++){
    var e=p[i], ok=false;
    if(e.id){ try{ if(document.querySelector('label[for="'+CSS.escape(e.id)+'"]')){ ok=true; } }catch(x){} }
    if(!ok && e.closest && e.closest('label')){ ok=true; }
    if(!ok && (e.getAttribute('aria-label')||'').trim()){ ok=true; }
    if(!ok && e.getAttribute('aria-labelledby')){ ok=true; }
    if(!ok && (e.getAttribute('title')||'').trim()){ ok=true; }
    if(!ok){ r.poleZle++; }
  }
  var f=document.querySelectorAll('iframe');
  r.ramka=f.length;
  for(var i=0;i<f.length;i++){ if(!(f[i].getAttribute('title')||'').trim()){ r.ramkaZle++; } }
  return JSON.stringify(r);
 }catch(err){ return JSON.stringify({blad:String(err)}); }
})()
'@

# ---------------------------------------------------------------- petla glowna
$wyniki = New-Object System.Collections.Generic.List[object]
$licznik = 0
$start = Get-Date

try {
    foreach ($dom in $lista) {
        $licznik++
        $rekord = [ordered]@{
            Domena = $dom; Stan = "blad"; Znakow = 0; Tytul = ""
            ImgBezAlt = 0; LinkiBezTekstu = 0; PolaBezEtykiety = 0; IframeBezTytulu = 0
            BrakLang = ""; BrakH1 = ""; Obrazkow = 0; Linkow = 0; Pol = 0; Razem = 0
        }
        $karta = $null; $k = $null
        try {
            $karta = Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/new?url=about:blank" -f $Port) -Method Put -TimeoutSec 10
            $k = Polacz $karta.webSocketDebuggerUrl $Port
            if ($null -eq $k) { throw "brak polaczenia WebSocket" }

            [void](Wyslij $k @{ id = 1; method = "Page.enable" })
            [void](Odbierz $k 5000)
            [void](Wyslij $k @{ id = 2; method = "Page.navigate"; params = @{ url = ("https://" + $dom) } })

            $koniec = (Get-Date).AddSeconds($TimeoutSec)
            while ((Get-Date) -lt $koniec) {
                $w = Odbierz $k 5000
                if ($null -eq $w) { break }
                if ($w -match '"Page.loadEventFired"') { break }
            }
            Start-Sleep -Seconds 3   # czas na dorysowanie tresci po zdarzeniu load

            [void](Wyslij $k @{ id = 3; method = "Runtime.evaluate"; params = @{ expression = $skryptOceny; returnByValue = $true } })
            $surowy = $null
            for ($i = 0; $i -lt 10; $i++) {
                $w = Odbierz $k 12000
                if ($null -eq $w) { break }
                if ($w -match '"id":3') { $surowy = ($w | ConvertFrom-Json).result.result.value; break }
            }
            if ($surowy) {
                $o = $surowy | ConvertFrom-Json
                if ($o.blad) { throw ("blad w przegladarce: " + $o.blad) }
                $rekord.Stan            = "ok"
                $rekord.Znakow          = $o.znakow
                $rekord.Tytul           = $o.tytul
                $rekord.Obrazkow        = $o.img
                $rekord.Linkow          = $o.link
                $rekord.Pol             = $o.pole
                $rekord.ImgBezAlt       = $o.imgZle
                $rekord.LinkiBezTekstu  = $o.linkZle
                $rekord.PolaBezEtykiety = $o.poleZle
                $rekord.IframeBezTytulu = $o.ramkaZle
                if ($o.lang) { $rekord.BrakLang = "nie" } else { $rekord.BrakLang = "TAK" }
                if ($o.h1 -gt 0) { $rekord.BrakH1 = "nie" } else { $rekord.BrakH1 = "TAK" }
                $suma = $o.imgZle + $o.linkZle + $o.poleZle + $o.ramkaZle
                if (-not $o.lang) { $suma++ }
                $rekord.Razem = $suma
            }
            else { throw "brak odpowiedzi na Runtime.evaluate" }
        }
        catch { $rekord.Stan = ("blad: " + $_.Exception.Message) }
        finally {
            if ($k) { try { $k.Dispose() } catch { } }
            if ($karta -and $karta.id) {
                try { Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/close/{1}" -f $Port, $karta.id) -TimeoutSec 5 | Out-Null } catch { }
            }
        }

        $wyniki.Add([pscustomobject]$rekord)
        $opis = "{0,5}/{1}  {2,-34} {3,6} znakow  naruszen {4}" -f $licznik, $lista.Count, $dom, $rekord.Znakow, $rekord.Razem
        if ($rekord.Stan -ne "ok") { $opis = "{0,5}/{1}  {2,-34} {3}" -f $licznik, $lista.Count, $dom, $rekord.Stan }
        Write-Host $opis

        # Zapis czesciowy. Skan Toronto przepadl kiedys w calosci, bo tego nie bylo.
        if ($licznik % $ZapisCo -eq 0) {
            $wyniki | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8
            Write-Host ("      [zapisano {0} rekordow]" -f $wyniki.Count) -ForegroundColor DarkGray
        }
    }
}
finally {
    $wyniki | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8
    Posprzataj $profil
}

$czas = (Get-Date) - $start
Write-Host ""
Write-Host "=== WYNIK ==="
$wyniki | Group-Object Stan | Sort-Object Count -Descending | ForEach-Object {
    Write-Host ("  {0,-40} {1,5}" -f $_.Name, $_.Count)
}
$ok = @($wyniki | Where-Object { $_.Stan -eq "ok" })
if ($ok.Count -gt 0) {
    $zNaruszeniami = @($ok | Where-Object { $_.Razem -gt 0 })
    Write-Host ""
    Write-Host ("  Z naruszeniami: {0} z {1} = {2}%" -f $zNaruszeniami.Count, $ok.Count,
        ([math]::Round(100 * $zNaruszeniami.Count / $ok.Count, 1)).ToString($ci))
    $srednio = [math]::Round(($ok | Measure-Object Znakow -Average).Average, 0)
    Write-Host ("  Srednio tekstu po wyrenderowaniu: {0} znakow" -f $srednio)
}
Write-Host ""
Write-Host ("Zapisano: {0}" -f (Resolve-Path $OutputFile).Path)
Write-Host ("Czas: {0:hh\:mm\:ss}" -f $czas)
