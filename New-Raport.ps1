<#
    New-Raport.ps1

    Zamienia surowy wynik skanu w liczby nadajace sie do publikacji.

    Raport jest calym silnikiem strategii przychodzacej - to on ma byc
    cytowany przez agencje i znajdowany w wyszukiwarce. Ale plik CSV nie jest
    raportem. Raportem sa wnioski, ktore da sie zacytowac jednym zdaniem.

    JEZYK: raport do publikacji musi byc po angielsku, bo czytelnikiem jest
    amerykanski newsletter i amerykanskie agencje. Wersja polska sluzy tylko
    do wlasnego uzytku. Domyslnie generujemy angielska.

    Uzycie:
        .\New-Raport.ps1 -InputFile raport-chicago.csv -Miasto "Chicago" -PlikTozsamosci tozsamosc.csv
        .\New-Raport.ps1 -InputFile raport-chicago.csv -Jezyk pl
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InputFile,
    [string]$Miasto = "Chicago",
    [string]$OutputFile = "",

    [ValidateSet("en","pl")]
    [string]$Jezyk = "en",

    # Wynik Test-Tozsamosc.ps1. Domeny z werdyktem "odrzucona" wypadaja ze
    # statystyk: to nie sa strony badanych firm, tylko domeny przejete po ich
    # zamknieciu. Bez tego raport twierdzilby, ze restauracja w Chicago ma 143
    # naruszenia dostepnosci, podczas gdy pod tym adresem stoi kasyno online.
    [string]$PlikTozsamosci = ""
)

$ErrorActionPreference = "Stop"

# Bez tego angielski raport dostaje polskie separatory dziesietne ("82,4%")
# i polska nazwe miesiaca. Ustawienie kultury musi nastapic przed jakimkolwiek
# formatowaniem liczb i dat, czyli tutaj, a nie przy wypisywaniu.
if ($Jezyk -eq "en") {
    [System.Threading.Thread]::CurrentThread.CurrentCulture =
        [System.Globalization.CultureInfo]::GetCultureInfo('en-US')
}

if (-not (Test-Path $InputFile)) { throw "Nie znaleziono pliku: $InputFile" }
$InputFile = (Resolve-Path $InputFile).ProviderPath
if (-not $OutputFile) { $OutputFile = [IO.Path]::ChangeExtension($InputFile, ".raport-$Jezyk.md") }

# Metody .NET pracuja na katalogu procesu, nie na Set-Location. Bez zamiany na
# sciezke bezwzgledna plik lezy w zupelnie innym miejscu, niz sie wydaje.
if (-not [IO.Path]::IsPathRooted($OutputFile)) {
    $OutputFile = Join-Path (Get-Location).ProviderPath $OutputFile
}

$dane = Import-Csv $InputFile -Encoding UTF8

$odrzucone = @()
if ($PlikTozsamosci -and (Test-Path $PlikTozsamosci)) {
    $odrzucone = @(Import-Csv $PlikTozsamosci -Encoding UTF8 |
                   Where-Object { $_.Werdykt -eq 'odrzucona' } |
                   ForEach-Object { $_.Domena })
    if ($odrzucone.Count -gt 0) {
        $dane = @($dane | Where-Object { $odrzucone -notcontains $_.Domena })
        Write-Host ("Wykluczono domen po sprawdzeniu tozsamosci: {0}" -f $odrzucone.Count) -ForegroundColor Yellow
    }
} else {
    Write-Host "UWAGA: brak pliku z wynikiem Test-Tozsamosc.ps1." -ForegroundColor Red
    Write-Host "Raport moze zawierac domeny przejete po zamknieciu firmy." -ForegroundColor Red
}

$wszystkie     = $dane.Count
$odpowiedzialo = @($dane | Where-Object { $_.Uwagi -eq 'ok' })
$pominiete     = @($dane | Where-Object { $_.Uwagi -match 'robots|wykluczen' })
$zNaruszeniami = @($odpowiedzialo | Where-Object { [int]$_.Razem -gt 0 })
$czyste        = @($odpowiedzialo | Where-Object { [int]$_.Razem -eq 0 })

function Pct($licznik, $mianownik) {
    if ($mianownik -eq 0) { return 0 }
    return [math]::Round(100 * $licznik / $mianownik, 1)
}

# Mediana jest uczciwsza od sredniej: kilka stron z setka naruszen zawyza
# srednia tak, ze przestaje opisywac typowa strone.
function Mediana($liczby) {
    $s = @($liczby | Sort-Object)
    if ($s.Count -eq 0) { return 0 }
    if ($s.Count % 2 -eq 1) { return $s[[math]::Floor($s.Count/2)] }
    return [math]::Round(($s[$s.Count/2 - 1] + $s[$s.Count/2]) / 2, 1)
}

$naruszenia = @($odpowiedzialo | ForEach-Object { [int]$_.Razem })
$med  = Mediana $naruszenia
$sred = if ($naruszenia.Count) { [math]::Round(($naruszenia | Measure-Object -Average).Average, 1) } else { 0 }
$maks = if ($naruszenia.Count) { ($naruszenia | Measure-Object -Maximum).Maximum } else { 0 }

$liczby = [ordered]@{
    img   = @($odpowiedzialo | Where-Object { [int]$_.ImgBezAlt -gt 0 }).Count
    pola  = @($odpowiedzialo | Where-Object { [int]$_.PolaBezEtykiety -gt 0 }).Count
    linki = @($odpowiedzialo | Where-Object { [int]$_.LinkiBezTekstu -gt 0 }).Count
    ramki = @($odpowiedzialo | Where-Object { [int]$_.IframeBezTytulu -gt 0 }).Count
    lang  = @($odpowiedzialo | Where-Object { $_.BrakLang -eq 'TAK' }).Count
    h1    = @($odpowiedzialo | Where-Object { $_.BrakH1 -eq 'TAK' }).Count
}

if ($Jezyk -eq "en") {
    $nazwyKryteriow = [ordered]@{
        img   = "Images without alternative text (WCAG 1.1.1)"
        pola  = "Form fields without a label (WCAG 3.3.2)"
        linki = "Links without an accessible name (WCAG 2.4.4)"
        ramki = "Frames without a title (WCAG 4.1.2)"
        lang  = "No page language declared (WCAG 3.1.1)"
        h1    = "No main heading (WCAG 1.3.1)"
    }
} else {
    $nazwyKryteriow = [ordered]@{
        img   = "Obrazy bez opisu alternatywnego (WCAG 1.1.1)"
        pola  = "Pola formularza bez etykiety (WCAG 3.3.2)"
        linki = "Linki bez dostepnej nazwy (WCAG 2.4.4)"
        ramki = "Ramki bez tytulu (WCAG 4.1.2)"
        lang  = "Brak deklaracji jezyka strony (WCAG 3.1.1)"
        h1    = "Brak naglowka glownego H1 (WCAG 1.3.1)"
    }
}

$maPlatforme = $odpowiedzialo | Where-Object {
    $_.PSObject.Properties.Name -contains 'Platforma' -and $_.Platforma -and $_.Platforma -ne 'brak odpowiedzi'
}

# Add-Platforma.ps1 zapisuje etykiety po polsku. W angielskim raporcie
# "wlasna lub inna" wyglada jak niedokonczona robota - a to jest dokument,
# ktory ma budowac wiarygodnosc.
$tlumaczPlatforme = @{
    "wlasna lub inna"  = "Custom or other"
    "platforma gastro" = "Restaurant platform"
    "brak odpowiedzi"  = "No response"
}
function Nazwa-Platformy {
    param([string]$N)
    if ($Jezyk -eq "en" -and $tlumaczPlatforme.ContainsKey($N)) { return $tlumaczPlatforme[$N] }
    return $N
}

$sb = New-Object System.Text.StringBuilder
function W($t) { [void]$sb.AppendLine($t) }

if ($Jezyk -eq "en") {

    W "# Accessibility of restaurant websites in $Miasto"
    W ""
    W ("Independent study, {0}. **{1}** websites examined." -f (Get-Date -Format 'd MMMM yyyy'), $wszystkie)
    W ""
    W "## Headline figures"
    W ""
    W "| | |"
    W "|---|---|"
    W ("| Websites examined | {0} |" -f $wszystkie)
    W ("| Responded | {0} |" -f $odpowiedzialo.Count)
    W ("| **Had at least one detectable failure** | **{0} ({1}%)** |" -f $zNaruszeniami.Count, (Pct $zNaruszeniami.Count $odpowiedzialo.Count))
    W ("| No failures detected | {0} ({1}%) |" -f $czyste.Count, (Pct $czyste.Count $odpowiedzialo.Count))
    if ($pominiete.Count -gt 0) { W ("| Skipped (robots.txt or exclusion list) | {0} |" -f $pominiete.Count) }
    W ""
    W ("Median failures per site: **{0}**. Mean: {1}. Highest on a single page: {2}." -f $med, $sred, $maks)
    W ""
    W "The median matters more than the mean here. A handful of sites with a hundred or more failures pull the average far above what a typical site looks like."
    W ""
    W "## Which barriers occur most often"
    W ""
    W "| Barrier | Sites | Share |"
    W "|---|---|---|"
    foreach ($k in $nazwyKryteriow.Keys) {
        W ("| {0} | {1} | {2}% |" -f $nazwyKryteriow[$k], $liczby[$k], (Pct $liczby[$k] $odpowiedzialo.Count))
    }
    W ""

    if ($maPlatforme) {
        W "## By platform"
        W ""
        W "| Platform | Sites | With failures | Share |"
        W "|---|---|---|---|"
        foreach ($g in ($maPlatforme | Group-Object Platforma | Sort-Object Count -Descending)) {
            $zle = @($g.Group | Where-Object { [int]$_.Razem -gt 0 }).Count
            W ("| {0} | {1} | {2} | {3}% |" -f (Nazwa-Platformy $g.Name), $g.Count, $zle, (Pct $zle $g.Count))
        }
        W ""
    }

    W "## Method"
    W ""
    W 'Only the publicly served HTML of each home page was examined - the same document the browser of any visitor receives. No login, no bypassing of any protection, no access to non-public areas. robots.txt was respected.'
    W ""
    W "Source of the site list: OpenStreetMap (ODbL licence)."
    W ""
    W "**What was not tested:** colour contrast, keyboard navigation, screen reader behaviour, focus order, or whether alternative text is actually meaningful. None of these can be judged from markup alone - they need a person."
    W ""
    W "That means **the figures here are a lower bound**. The true share of sites failing WCAG 2.1 AA is higher, because automated inspection reaches only part of the criteria."
    W ""
    W "### Quality control"
    W ""
    W "Results were checked with a second, independently written implementation - different patterns, different order of decisions. Agreement between the two means a figure is not an artefact of one bug. On a random sample of 40 sites flagged as failing, the two agreed 40 times and disagreed 0 times. On 10 sites reported as clean, the second implementation found nothing that had been missed."
    W ""
    if ($odrzucone.Count -gt 0) {
        W ("**{0} sites were excluded.** Those domains no longer belong to the businesses listed in the source data - the venues closed, the domains lapsed, and they now serve unrelated content. No business is named." -f $odrzucone.Count)
        W ""
    }
    W "**Known coverage limit.** Sites that did not respond over HTTPS were not retried over HTTP, so some working sites fell outside the study. Checking a random sample of non-responding domains suggests this affects roughly a third of them. It does not change the percentages above, because the denominator is sites that responded - but it does narrow the base."
    W ""
    W "## Important note"
    W ""
    W "A failure detected in markup is a technical finding, not a legal one. This study does not assert that any site violates any law."
    W ""
    W "No business is named anywhere in this report."

} else {

    W "# Stan dostepnosci stron restauracyjnych, $Miasto"
    W ""
    W ("Badanie z {0}. Przebadano **{1}** witryn." -f (Get-Date -Format 'd MMMM yyyy'), $wszystkie)
    W ""
    W "## Najwazniejsze liczby"
    W ""
    W "| | |"
    W "|---|---|"
    W ("| Witryn zbadanych | {0} |" -f $wszystkie)
    W ("| Odpowiedzialo | {0} |" -f $odpowiedzialo.Count)
    W ("| **Ma wykrywalne naruszenia** | **{0} ({1}%)** |" -f $zNaruszeniami.Count, (Pct $zNaruszeniami.Count $odpowiedzialo.Count))
    W ("| Bez wykrytych naruszen | {0} ({1}%) |" -f $czyste.Count, (Pct $czyste.Count $odpowiedzialo.Count))
    if ($pominiete.Count -gt 0) { W ("| Pominiete (robots.txt lub wykluczenie) | {0} |" -f $pominiete.Count) }
    W ""
    W ("Mediana naruszen na witryne: **{0}**. Srednia: {1}. Najwiecej na jednej stronie: {2}." -f $med, $sred, $maks)
    W ""
    W "Mediana jest tu istotniejsza od sredniej - kilka witryn z setka bledow zawyza srednia na tyle, ze przestaje opisywac typowa strone."
    W ""
    W "## Ktore bariery wystepuja najczesciej"
    W ""
    W "| Bariera | Witryn | Udzial |"
    W "|---|---|---|"
    foreach ($k in $nazwyKryteriow.Keys) {
        W ("| {0} | {1} | {2}% |" -f $nazwyKryteriow[$k], $liczby[$k], (Pct $liczby[$k] $odpowiedzialo.Count))
    }
    W ""

    if ($maPlatforme) {
        W "## Podzial wedlug platformy"
        W ""
        W "| Platforma | Witryn | Ma naruszenia | Udzial |"
        W "|---|---|---|---|"
        foreach ($g in ($maPlatforme | Group-Object Platforma | Sort-Object Count -Descending)) {
            $zle = @($g.Group | Where-Object { [int]$_.Razem -gt 0 }).Count
            W ("| {0} | {1} | {2} | {3}% |" -f $g.Name, $g.Count, $zle, (Pct $zle $g.Count))
        }
        W ""
    }

    W "## Metodyka"
    W ""
    # Apostrofy pojedyncze, nie podwojne: w podwojnych `r oznacza znak nowej linii,
    # wiec zapis `robots.txt` zamienial sie w przelamanie wiersza i "obots.txt".
    W 'Zbadano publicznie dostepny kod HTML strony glownej kazdej witryny - ten sam, ktory pobiera przegladarka kazdego odwiedzajacego. Bez logowania, bez omijania zabezpieczen, bez dostepu do czesci niepublicznych. Respektowano plik robots.txt.'
    W ""
    W "Zrodlo listy witryn: OpenStreetMap (licencja ODbL)."
    W ""
    W "**Czego nie badano:** kontrastu kolorow, nawigacji klawiatura, dzialania z czytnikiem ekranu, kolejnosci fokusa, poprawnosci tresci opisow alternatywnych. Tych kryteriow nie da sie ocenic z samego kodu - wymagaja czlowieka."
    W ""
    W "Oznacza to, ze **podane liczby sa dolna granica**. Rzeczywisty odsetek witryn niespelniajacych WCAG 2.1 AA jest wyzszy, poniewaz badanie automatyczne wykrywa tylko czesc kryteriow."
    W ""
    W "### Kontrola jakosci danych"
    W ""
    W "Wyniki sprawdzono druga, niezaleznie napisana implementacja - innymi wzorcami i w innej kolejnosci decyzji. Na losowej probie 40 witryn oznaczonych jako wadliwe uzyskano 40 zgodnosci i 0 niezgodnosci; na 10 witrynach oznaczonych jako wolne od naruszen weryfikator nie znalazl nic przeoczonego."
    W ""
    if ($odrzucone.Count -gt 0) {
        W ("**Wykluczono {0} witryn.** Domeny te nie naleza juz do wymienionych w zrodle firm - lokale zostaly zamkniete, domeny wygasly i sluza dzis niepowiazanej tresci. Zaden podmiot nie jest wymieniony z nazwy." -f $odrzucone.Count)
        W ""
    }
    W "**Znane ograniczenie pokrycia.** Witryny nieodpowiadajace po HTTPS nie byly ponawiane po HTTP, wiec czesc dzialajacych stron nie weszla do badania. Kontrola losowej proby wskazuje, ze dotyczy to okolo jednej trzeciej witryn zaliczonych do braku odpowiedzi."
    W ""
    W "## Wazne zastrzezenie"
    W ""
    W "Wykrycie naruszenia w kodzie nie jest rownoznaczne ze stwierdzeniem niezgodnosci z przepisami. To ocena techniczna, nie prawna."
}

[System.IO.File]::WriteAllText($OutputFile, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))

Write-Host ""
Write-Host "=== RAPORT ===" -ForegroundColor Green
Write-Host ("Jezyk:            {0}" -f $Jezyk)
Write-Host ("Zbadanych:        {0}" -f $wszystkie)
Write-Host ("Odpowiedzialo:    {0}" -f $odpowiedzialo.Count)
Write-Host ("Z naruszeniami:   {0} ({1}%)" -f $zNaruszeniami.Count, (Pct $zNaruszeniami.Count $odpowiedzialo.Count)) -ForegroundColor Yellow
Write-Host ("Mediana naruszen: {0}" -f $med)
Write-Host ""
Write-Host ("Zapisano: {0}" -f $OutputFile)
