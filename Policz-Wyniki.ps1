# Policz-Wyniki.ps1
#
# Liczy WSZYSTKIE liczby potrzebne do raportu, z jednego zrodla, jednym
# poleceniem. Zadna liczba na stronie nie ma prawa powstac inaczej niz tutaj -
# recznie skladane liczby juz raz nas kosztowaly bledny naglowek.
#
# Wejscie:
#   klasyfikacja-pelna.csv   - werdykt, kod HTTP i nasz pomiar dla kazdej domeny
#   axe-wynik-1.csv, axe-wynik-2.csv - pomiar silnikiem axe-core firmy Deque
#   raport-chicago.csv, raport-toronto.csv - przypisanie domeny do miasta
#
# UWAGA: plik musi byc czysto ASCII (PowerShell 5.1 czyta skrypty jako ANSI).

param([string]$Wyjscie = "wyniki-koncowe.txt")

$ErrorActionPreference = "Stop"
$ci = [System.Globalization.CultureInfo]::InvariantCulture
Set-Location $PSScriptRoot

function Proc { param([int]$Licznik, [int]$Mianownik)
    if ($Mianownik -eq 0) { return "0" }
    return ([math]::Round(100 * $Licznik / $Mianownik, 1)).ToString($ci)
}
function Mediana { param($Liczby)
    $s = @($Liczby | Sort-Object)
    if ($s.Count -eq 0) { return 0 }
    return $s[[math]::Floor($s.Count / 2)]
}

$wy = New-Object System.Collections.Generic.List[string]
function Linia { param([string]$T = "") ; $wy.Add($T) ; Write-Host $T }

# --------------------------------------------------------------- wczytanie
$klas = @(Import-Csv klasyfikacja-pelna.csv -Encoding UTF8)
$axe = @()
foreach ($f in @('axe-wynik-1.csv', 'axe-wynik-2.csv')) {
    if (Test-Path $f) { $axe += @(Import-Csv $f -Encoding UTF8) }
}
$miasto = @{}
foreach ($p in @(@('raport-chicago.csv', 'Chicago'), @('raport-toronto.csv', 'Toronto'))) {
    if (Test-Path $p[0]) { foreach ($r in Import-Csv $p[0] -Encoding UTF8) { $miasto[$r.Domena] = $p[1] } }
}
$mapaAxe = @{}
foreach ($a in $axe) { if ($a.Stan -eq 'ok') { $mapaAxe[$a.Domena] = $a } }

Linia "==============================================================="
Linia ("  WYNIKI KONCOWE - policzone {0}" -f (Get-Date -Format "yyyy-MM-dd HH:mm"))
Linia "==============================================================="
Linia

# ------------------------------------------------------------------ zasieg
Linia "--- ZASIEG ---"
Linia ("  domen sprawdzanych        : {0}" -f $klas.Count)
$ok = @($klas | Where-Object { $_.Werdykt -eq 'ok' })
Linia ("  z werdyktem 'dzialajaca'  : {0}" -f $ok.Count)
Linia ("  zbadanych silnikiem axe   : {0}" -f $mapaAxe.Count)
Linia

Linia "--- DLACZEGO ODPADLY POZOSTALE ---"
$klas | Where-Object { $_.Werdykt -ne 'ok' } | Group-Object Werdykt | Sort-Object Count -Descending | ForEach-Object {
    Linia ("  {0,-36} {1,5}" -f $_.Name, $_.Count)
}
Linia

# ----------------------------------------------------------- wynik glowny
$zAxe = @($ok | Where-Object { $mapaAxe.ContainsKey($_.Domena) })
$zleAxe = @($zAxe | Where-Object { [int]$mapaAxe[$_.Domena].AxeRegul -gt 0 })
Linia "--- WYNIK GLOWNY (silnik axe-core, WCAG 2.1 AA) ---"
Linia ("  witryn zbadanych    : {0}" -f $zAxe.Count)
Linia ("  z naruszeniami      : {0} = {1}%" -f $zleAxe.Count, (Proc $zleAxe.Count $zAxe.Count))
Linia ("  mediana regul       : {0}" -f (Mediana ($zAxe | ForEach-Object { [int]$mapaAxe[$_.Domena].AxeRegul })))
Linia ("  mediana elementow   : {0}" -f (Mediana ($zAxe | ForEach-Object { [int]$mapaAxe[$_.Domena].AxeWezlow })))
Linia

# ------------------------------------------------------------- wg miasta
Linia "--- WEDLUG MIASTA ---"
foreach ($m in @('Chicago', 'Toronto')) {
    $w = @($zAxe | Where-Object { $miasto[$_.Domena] -eq $m })
    if ($w.Count -eq 0) { continue }
    $z = @($w | Where-Object { [int]$mapaAxe[$_.Domena].AxeRegul -gt 0 })
    Linia ("  {0,-8} zbadanych {1,5}   z naruszeniami {2,5} = {3}%   mediana {4}" -f `
        $m, $w.Count, $z.Count, (Proc $z.Count $w.Count), (Mediana ($w | ForEach-Object { [int]$mapaAxe[$_.Domena].AxeRegul })))
}
Linia

# --------------------------------------------------------------- bariery
Linia "--- NAJCZESTSZE BARIERY (odsetek witryn, na ktorych wystepuje) ---"
$licz = @{}
foreach ($d in $zAxe) {
    foreach ($p in ($mapaAxe[$d.Domena].Szczegoly -split ';')) {
        $p = $p.Trim(); if ($p -eq '') { continue }
        $k = ($p -split '=')[0]
        $licz[$k] = [int]$licz[$k] + 1
    }
}
$licz.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 14 | ForEach-Object {
    Linia ("  {0,-26} {1,5} witryn = {2}%" -f $_.Key, $_.Value, (Proc $_.Value $zAxe.Count))
}
Linia

# ------------------------------------------------- porownanie dwoch silnikow
Linia "--- POROWNANIE: NASZ POMIAR vs AXE ---"
$naszZle = @($zAxe | Where-Object { [int]$_.Razem -gt 0 })
Linia ("  nasz silnik  : {0} z {1} = {2}%" -f $naszZle.Count, $zAxe.Count, (Proc $naszZle.Count $zAxe.Count))
Linia ("  axe (Deque)  : {0} z {1} = {2}%" -f $zleAxe.Count, $zAxe.Count, (Proc $zleAxe.Count $zAxe.Count))
$zgodne = @($zAxe | Where-Object {
    (([int]$_.Razem -gt 0) -and ([int]$mapaAxe[$_.Domena].AxeRegul -gt 0)) -or
    (([int]$_.Razem -eq 0) -and ([int]$mapaAxe[$_.Domena].AxeRegul -eq 0))
})
Linia ("  zgodnosc 'ma / nie ma naruszen' : {0}%" -f (Proc $zgodne.Count $zAxe.Count))
Linia

# ------------------------------------------------------------ nakladki
$zNakladka = @($ok | Where-Object { $_.BylModal -eq 'TAK' })
Linia "--- NAKLADKI I BANERY ---"
Linia ("  witryn z oknem modalnym lub banerem: {0} = {1}%" -f $zNakladka.Count, (Proc $zNakladka.Count $ok.Count))
Linia ("  (bez ich zdjecia tyle pomiarow dotyczyloby banera, nie strony)")
Linia

# ------------------------------------------ czego axe nie rozstrzyga
$niep = @($zAxe | Where-Object { [int]$mapaAxe[$_.Domena].AxeNiepewnych -gt 0 })
Linia "--- CZEGO AXE NIE ROZSTRZYGA ---"
Linia ("  witryn z przypadkami nierozstrzygnietymi: {0} = {1}%" -f $niep.Count, (Proc $niep.Count $zAxe.Count))
Linia ("  srednio na witryne: {0:N1}" -f (($zAxe | ForEach-Object { [int]$mapaAxe[$_.Domena].AxeNiepewnych } | Measure-Object -Average).Average))
Linia ("  axe zglasza naruszenie tylko gdy jest pewny - te przypadki NIE sa")
Linia ("  liczone jako naruszenia, wiec wynik jest podloga, nie sufitem.")
Linia

$wy | Set-Content $Wyjscie -Encoding UTF8
Write-Host ""
Write-Host ("Zapisano: {0}" -f (Resolve-Path $Wyjscie).Path)
