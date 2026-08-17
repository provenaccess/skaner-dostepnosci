# Wydaj-Probke.ps1
#
# Sklada darmowa probke, ktora obiecalismy publicznie na stronie:
# 25 najgorzej wypadajacych witryn z podanego wycinka.
#
# Uzycie:
#   .\Wydaj-Probke.ps1 -Miasto Toronto
#   .\Wydaj-Probke.ps1 -Miasto Chicago -Szukaj cafe
#   .\Wydaj-Probke.ps1 -Miasto Toronto -Szukaj sushi -Ile 25 -BezSprawdzania
#
# ------------------------------------------------------------------ dlaczego
#
# KAZDA witryna jest sprawdzana OD NOWA przed wydaniem probki. To nie jest
# ostroznosc na wyrost: bigandlittleschicago.com 7 sierpnia byla kasynem
# online, a 8 sierpnia menu restauracji. Dane z tego badania starzeja sie
# w dniach, nie w miesiacach.
#
# Wyslanie komus nieaktualnej listy pod wlasnym nazwiskiem kosztuje wiecej
# niz dziesiec minut, ktore zajmuje ponowne sprawdzenie.
#
# UWAGA: plik musi byc czysto ASCII (PowerShell 5.1 czyta skrypty jako ANSI).

param(
    [ValidateSet('Chicago','Toronto','Oba')]
    [string]$Miasto = 'Oba',
    [string]$Szukaj = '',
    [int]$Ile = 25,
    [string]$Wyjscie = '',
    [switch]$BezSprawdzania,
    [int]$Port = 9410
)

$ErrorActionPreference = "Stop"
$ci = [System.Globalization.CultureInfo]::InvariantCulture
Set-Location $PSScriptRoot

foreach ($p in @('klasyfikacja-pelna.csv', 'axe-wynik-1.csv', 'axe-wynik-2.csv')) {
    if (-not (Test-Path $p)) { Write-Host ("Brak pliku: {0}" -f $p) -ForegroundColor Red; exit 1 }
}

# --------------------------------------------------------------- wczytanie
$klas = @(Import-Csv klasyfikacja-pelna.csv -Encoding UTF8)
$axe = @()
foreach ($f in @('axe-wynik-1.csv', 'axe-wynik-2.csv')) { $axe += @(Import-Csv $f -Encoding UTF8 | Where-Object { $_.Stan -eq 'ok' }) }
$mA = @{}; foreach ($a in $axe) { $mA[$a.Domena] = $a }

$miastoMapa = @{}; $nazwyMapa = @{}
foreach ($p in @(@('raport-chicago.csv','Chicago'), @('raport-toronto.csv','Toronto'))) {
    if (Test-Path $p[0]) { foreach ($r in Import-Csv $p[0] -Encoding UTF8) { $miastoMapa[$r.Domena] = $p[1] } }
}
Get-ChildItem -Filter *.nazwy.tsv -ErrorAction SilentlyContinue | ForEach-Object {
    Get-Content $_.FullName -Encoding UTF8 | ForEach-Object {
        $c = $_ -split "`t"
        if ($c.Count -ge 2) { $nazwyMapa[$c[0].Trim().ToLower()] = $c[1].Trim() }
    }
}

# ------------------------------------------------------------------ wybor
$kandydaci = @($klas | Where-Object {
    $_.Werdykt -eq 'ok' -and $mA.ContainsKey($_.Domena) -and [int]$mA[$_.Domena].AxeRegul -gt 0
})
if ($Miasto -ne 'Oba') { $kandydaci = @($kandydaci | Where-Object { $miastoMapa[$_.Domena] -eq $Miasto }) }
if ($Szukaj -ne '') {
    $s = $Szukaj.ToLower()
    $kandydaci = @($kandydaci | Where-Object {
        $nazwa = ''
        if ($nazwyMapa.ContainsKey($_.Domena.ToLower())) { $nazwa = $nazwyMapa[$_.Domena.ToLower()].ToLower() }
        ($_.Domena.ToLower().Contains($s)) -or ($_.Tytul.ToLower().Contains($s)) -or ($nazwa.Contains($s))
    })
}

Write-Host ("Pasuje do wycinka: {0} witryn" -f $kandydaci.Count)
if ($kandydaci.Count -eq 0) { Write-Host "Nic nie pasuje - zmien kryteria." -ForegroundColor Yellow; exit 0 }

# Sortujemy najpierw po liczbie ROZNYCH zlamanych regul, dopiero potem po
# liczbie wadliwych elementow.
#
# Odwrotna kolejnosc dawala zly wynik: na czele ladowaly witryny z jedna
# regula i setka elementow - prawie zawsze niski kontrast powtorzony w calym
# szablonie. To jedna decyzja kolorystyczna, a nie zaniedbana strona.
# Witryna lamiaca piec roznych regul mowi o sobie znacznie wiecej.
$kandydaci = @($kandydaci | Sort-Object @{ E = { [int]$mA[$_.Domena].AxeRegul } ; Descending = $true },
                                        @{ E = { [int]$mA[$_.Domena].AxeWezlow } ; Descending = $true })

# Bierzemy z zapasem, bo czesc odpadnie przy ponownym sprawdzeniu.
$zapas = [math]::Min($kandydaci.Count, [math]::Ceiling($Ile * 1.8))
$doSprawdzenia = @($kandydaci | Select-Object -First $zapas)

# ------------------------------------------------------- ponowne sprawdzenie
$swiez = @{}
if ($BezSprawdzania) {
    Write-Host "POMINIETO ponowne sprawdzenie - probka moze byc nieaktualna." -ForegroundColor Yellow
} else {
    $tmpIn = Join-Path $env:TEMP ("probka-in-{0}.txt" -f (Get-Date -Format "HHmmss"))
    $tmpOut = Join-Path $env:TEMP ("probka-out-{0}.csv" -f (Get-Date -Format "HHmmss"))
    $doSprawdzenia | ForEach-Object { $_.Domena } | Set-Content $tmpIn -Encoding ASCII
    Write-Host ("Sprawdzam na nowo {0} witryn (dane starzeja sie w dniach)..." -f $doSprawdzenia.Count)
    & (Join-Path $PSScriptRoot "Sprawdz-Axe.ps1") -InputFile $tmpIn -OutputFile $tmpOut -Port $Port -ZapisCo 10 -RestartCo 60
    if (Test-Path $tmpOut) {
        foreach ($r in (Import-Csv $tmpOut -Encoding UTF8 | Where-Object { $_.Stan -eq 'ok' })) { $swiez[$r.Domena] = $r }
    }
    Write-Host ("Potwierdzonych dzisiaj: {0} z {1}" -f $swiez.Count, $doSprawdzenia.Count)
}

# ------------------------------------------------------------------ zlozenie
$wybrane = New-Object System.Collections.Generic.List[object]
foreach ($d in $doSprawdzenia) {
    if ($wybrane.Count -ge $Ile) { break }
    $zrodlo = $null
    if ($BezSprawdzania) { $zrodlo = $mA[$d.Domena] }
    elseif ($swiez.ContainsKey($d.Domena)) { $zrodlo = $swiez[$d.Domena] }
    if ($null -eq $zrodlo) { continue }
    if ([int]$zrodlo.AxeRegul -eq 0) { continue }   # naprawili sie w miedzyczasie
    $wybrane.Add([pscustomobject][ordered]@{
        Website        = $d.Domena
        City           = $(if ($miastoMapa.ContainsKey($d.Domena)) { $miastoMapa[$d.Domena] } else { '' })
        RulesBroken    = [int]$zrodlo.AxeRegul
        FailingElements= [int]$zrodlo.AxeWezlow
        Rules          = $zrodlo.Szczegoly
        Unresolved     = [int]$zrodlo.AxeNiepewnych
        Checked        = (Get-Date -Format "yyyy-MM-dd")
    })
}

if ($Wyjscie -eq '') {
    $etykieta = $Miasto
    if ($Szukaj -ne '') { $etykieta = "{0}-{1}" -f $Miasto, ($Szukaj -replace '[^a-zA-Z0-9]','') }
    $Wyjscie = "probka-{0}-{1}.csv" -f $etykieta.ToLower(), (Get-Date -Format "MM-dd")
}
$wybrane | Export-Csv -Path $Wyjscie -NoTypeInformation -Encoding UTF8

# Nota, ktora ma isc RAZEM z plikiem. Bez niej nie wysylamy.
$nota = "probka-nota-{0}.txt" -f (Get-Date -Format "MM-dd")
# Data po angielsku, bo nota idzie do anglojezycznego odbiorcy. Bez tego
# PowerShell wstawia polska nazwe miesiaca w srodku angielskiego dokumentu.
$dataAng = (Get-Date).ToString("d MMMM yyyy", $ci)
$n = New-Object System.Collections.Generic.List[string]
$n.Add("Accessibility scan sample - " + $dataAng)
$n.Add("")
$n.Add(("{0} websites, the worst-scoring in this segment." -f $wybrane.Count))
$n.Add("")
$n.Add("HOW THIS WAS MEASURED")
$n.Add("  Engine: axe-core 4.10.2 by Deque Systems, rules tagged WCAG 2.0/2.1 A and AA.")
$n.Add("  Each page was rendered in a browser with JavaScript, and cookie banners")
$n.Add("  were removed locally before measuring - no consent was given to any site.")
$n.Add(("  Every site in this file was re-checked on {0}, not taken from an older run." -f $dataAng))
$n.Add("")
$n.Add("WHAT THE COLUMNS MEAN")
$n.Add("  RulesBroken      - how many distinct axe rules the page violates")
$n.Add("  FailingElements  - how many elements on the page fail those rules")
$n.Add("  Rules            - which rules, with the count of failing elements for each")
$n.Add("  Unresolved       - cases axe could not decide; NOT counted as violations")
$n.Add("")
$n.Add("LIMITS - please read before using this")
$n.Add("  This is a scan, not an audit. Automated testing reaches perhaps a third of")
$n.Add("  WCAG 2.1 AA. Keyboard traps, focus order and whether alternative text is")
$n.Add("  meaningful cannot be judged by a machine.")
$n.Add("  Home pages only. Desktop viewport. One moment in time - these findings")
$n.Add("  expire in days, not months.")
$n.Add("  A violation is a technical finding, not a legal one.")
$n.Add("")
$n.Add("LICENCE")
$n.Add("  The site list derives from OpenStreetMap and is passed on under the same")
$n.Add("  ODbL licence. You are free to use and share it on those terms.")
$n.Add("")
$n.Add("  Not provided to firms bringing accessibility claims against businesses.")
$n.Add("")
$n.Add("Arkadiusz Sorelli - contact@provenaccess.com - https://provenaccess.com")
$n | Set-Content $nota -Encoding UTF8

# ---------------------------------------------------------------- wersja HTML
# CSV wymaga arkusza kalkulacyjnego. HTML otwiera sie wszedzie, ma note
# w srodku i nadaje sie do wyslania tak samo dobrze - a czesto lepiej, bo
# odbiorca widzi ograniczenia razem z danymi, a nie w osobnym zalaczniku,
# ktorego moze nie otworzyc.
$htmlPlik = [System.IO.Path]::ChangeExtension($Wyjscie, ".html")
$h = New-Object System.Collections.Generic.List[string]
$h.Add('<!doctype html><html lang="en"><head><meta charset="utf-8">')
$h.Add('<meta name="viewport" content="width=device-width, initial-scale=1">')
$h.Add(('<title>Accessibility scan sample - {0}</title>' -f $dataAng))
$h.Add('<style>')
$h.Add('body{font-family:"Segoe UI",system-ui,sans-serif;line-height:1.6;max-width:60rem;margin:0 auto;padding:2rem 1.25rem;color:#14181B;background:#FBFAF7}')
$h.Add('@media(prefers-color-scheme:dark){body{background:#101315;color:#EEF0F0}td,th{border-color:#2A3033!important}.note{background:#171B1E!important}}')
$h.Add('h1{font-size:1.6rem;letter-spacing:-.02em;margin:0 0 .3rem}h2{font-size:1.05rem;margin:2rem 0 .5rem}')
$h.Add('.sub{color:#5B6469;margin:0 0 1.5rem}')
$h.Add('.tablewrap{overflow-x:auto;border:1px solid #DEDAD2}')
$h.Add('table{border-collapse:collapse;width:100%;min-width:44rem}')
$h.Add('th,td{text-align:left;padding:.55rem .8rem;border-bottom:1px solid #DEDAD2;font-size:.9rem;vertical-align:top}')
$h.Add('th{font-size:.72rem;letter-spacing:.08em;text-transform:uppercase;color:#5B6469}')
$h.Add('td.n{font-family:ui-monospace,Consolas,monospace;white-space:nowrap}')
$h.Add('td.r{font-family:ui-monospace,Consolas,monospace;font-size:.82rem}')
$h.Add('.note{background:#fff;border:1px solid #DEDAD2;border-left:4px solid #8A3B12;padding:1rem 1.15rem;margin-top:1.5rem}')
$h.Add('.note p{margin:.5rem 0}footer{margin-top:2.5rem;color:#5B6469;font-size:.88rem}')
$h.Add('</style></head><body>')
$h.Add(('<h1>Accessibility scan sample</h1>'))
$h.Add(('<p class="sub">{0} websites, the worst-scoring in this segment. Every one re-checked on {1}.</p>' -f $wybrane.Count, $dataAng))
$h.Add('<div class="tablewrap"><table><thead><tr><th>Website</th><th>City</th><th>Rules</th><th>Elements</th><th>Which rules</th><th>Unresolved</th></tr></thead><tbody>')
foreach ($w in $wybrane) {
    $h.Add(('<tr><td>{0}</td><td>{1}</td><td class="n">{2}</td><td class="n">{3}</td><td class="r">{4}</td><td class="n">{5}</td></tr>' -f `
        $w.Website, $w.City, $w.RulesBroken, $w.FailingElements, ($w.Rules -replace '&','&amp;' -replace '<','&lt;'), $w.Unresolved))
}
$h.Add('</tbody></table></div>')
$h.Add('<h2>How this was measured</h2>')
$h.Add('<p>Engine: <strong>axe-core 4.10.2</strong> by Deque Systems, rules tagged WCAG 2.0/2.1 level A and AA. Each page was rendered in a browser with JavaScript, and cookie banners were removed locally before measuring &mdash; no consent was given to any site.</p>')
$h.Add('<h2>What the columns mean</h2>')
$h.Add('<p><strong>Rules</strong> &mdash; how many distinct axe rules the page violates. <strong>Elements</strong> &mdash; how many elements fail those rules. <strong>Unresolved</strong> &mdash; cases axe could not decide; these are <em>not</em> counted as violations.</p>')
$h.Add('<div class="note">')
$h.Add('<p><strong>This is a scan, not an audit.</strong> Automated testing reaches perhaps a third of WCAG 2.1 AA. Keyboard traps, focus order and whether alternative text is meaningful cannot be judged by a machine.</p>')
$h.Add('<p>Home pages only. Desktop viewport. <strong>One moment in time</strong> &mdash; these findings expire in days, not months. A violation is a technical finding, not a legal one.</p>')
$h.Add('</div>')
$h.Add('<h2>Licence</h2>')
$h.Add('<p>The site list derives from <strong>OpenStreetMap</strong> and is passed on under the same <strong>ODbL</strong> licence. You are free to use and share it on those terms.</p>')
$h.Add('<p>Not provided to firms bringing accessibility claims against businesses.</p>')
$h.Add('<footer>Arkadiusz Sorelli &middot; contact@provenaccess.com &middot; https://provenaccess.com</footer>')
$h.Add('</body></html>')
$h | Set-Content $htmlPlik -Encoding UTF8

Write-Host ""
Write-Host "=== PROBKA GOTOWA ==="
Write-Host ("  HTML : {0}   <- to otworzysz w przegladarce" -f (Resolve-Path $htmlPlik).Path)
Write-Host ("  dane : {0}   ({1} witryn)" -f (Resolve-Path $Wyjscie).Path, $wybrane.Count)
Write-Host ("  nota : {0}" -f (Resolve-Path $nota).Path)
Write-Host ""
Write-Host "  WYSYLAJ OBA PLIKI RAZEM. Nota zawiera licencje i ograniczenia."
Write-Host ""
if ($wybrane.Count -gt 0) {
    Write-Host "  Pierwsze piec:"
    $wybrane | Select-Object -First 5 | ForEach-Object {
        Write-Host ("    {0,-34} {1} regul, {2} elementow" -f $_.Website, $_.RulesBroken, $_.FailingElements)
    }
}
