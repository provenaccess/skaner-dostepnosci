<#
    Add-Platforma.ps1

    Dopisuje kolumne z rozpoznana platforma do gotowego wyniku skanu.

    Po co osobny skrypt: wykrywanie platformy dodalem do skanera juz po starcie
    duzego przebiegu, wiec tamte wyniki tej kolumny nie maja. Ponowny pelny skan
    kosztowalby okolo 100 minut, bo pobiera tez podstrony kontaktowe i robots.txt.
    Ten przebieg pobiera wylacznie strone glowna - jedno zapytanie na domene.

    Rozbicie na platformy jest najbardziej cytowalna czescia raportu: dane
    o pozwach ADA pokazuja 44% spraw przeciwko sklepom na Shopify, wiec
    porownanie "ktora platforma wypada najgorzej" ma gotowego odbiorce.

    Uzycie:
        .\Add-Platforma.ps1 -InputFile raport-chicago.csv
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$InputFile,
    [int]$DelayMs = 250,
    [int]$TimeoutSec = 8,
    [switch]$SkipCertCheck
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if ($SkipCertCheck) {
    if (-not ("TrustAllCerts2" -as [type])) {
        Add-Type -TypeDefinition @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class TrustAllCerts2 : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint sp, X509Certificate cert, WebRequest req, int problem) {
        return true;
    }
}
"@
    }
    [Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCerts2
}

if (-not (Test-Path $InputFile)) { throw "Nie znaleziono pliku: $InputFile" }
$InputFile = (Resolve-Path $InputFile).ProviderPath

$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0 Safari/537.36"

function Get-Platforma {
    param([string]$Html)
    if (-not $Html) { return "brak odpowiedzi" }
    if ($Html -match '(?i)cdn\.shopify\.com|Shopify\.theme|myshopify\.com')      { return "Shopify" }
    if ($Html -match '(?i)wp-content/|wp-includes/|wp-json')                     { return "WordPress" }
    if ($Html -match '(?i)squarespace|static1\.squarespace\.com')                { return "Squarespace" }
    if ($Html -match '(?i)wix\.com|wixstatic|parastorage')                       { return "Wix" }
    if ($Html -match '(?i)webflow\.(io|com)')                                    { return "Webflow" }
    if ($Html -match '(?i)godaddy|wsimg\.com')                                   { return "GoDaddy" }
    if ($Html -match '(?i)duda(one)?\.com|dudamobile')                           { return "Duda" }
    if ($Html -match '(?i)weebly')                                               { return "Weebly" }
    if ($Html -match '(?i)toasttab|bentobox|popmenu|owner\.com|spoton|chownow')  { return "platforma gastro" }
    return "wlasna lub inna"
}

$dane = @(Import-Csv $InputFile -Encoding UTF8)
$doSprawdzenia = @($dane | Where-Object { $_.Uwagi -eq 'ok' })

Write-Host ("Rekordow w pliku: {0}, do sprawdzenia: {1}" -f $dane.Count, $doSprawdzenia.Count) -ForegroundColor Cyan
Write-Host ""

$mapa = @{}
$i = 0
foreach ($w in $doSprawdzenia) {
    $i++
    $d = $w.Domena
    Write-Progress -Activity "Rozpoznaje platformy" -Status "$i / $($doSprawdzenia.Count)  -  $d" `
                   -PercentComplete (($i / $doSprawdzenia.Count) * 100)
    try {
        $r = Invoke-WebRequest -Uri "https://$d" -UseBasicParsing -TimeoutSec $TimeoutSec `
             -UserAgent $UA -MaximumRedirection 5 -ErrorAction Stop
        $mapa[$d] = Get-Platforma $r.Content
    } catch {
        $mapa[$d] = "brak odpowiedzi"
    }
    # Postep co 50 pozycji - przy tysiacu domen brak jakiegokolwiek sygnalu
    # przez godzine to wada, ktora juz raz mnie ugryzla.
    if ($i % 50 -eq 0) {
        Write-Host ("  {0}/{1} gotowe" -f $i, $doSprawdzenia.Count) -ForegroundColor DarkGray
    }
    Start-Sleep -Milliseconds $DelayMs
}
Write-Progress -Activity "Rozpoznaje platformy" -Completed

# Kopia przed nadpisaniem - nauczone na wlasnej szkodzie.
$kopia = "$InputFile.przed-platformami.bak"
Copy-Item $InputFile $kopia -Force

$wynik = $dane | ForEach-Object {
    $p = if ($mapa.ContainsKey($_.Domena)) { $mapa[$_.Domena] } else { "" }
    $_ | Add-Member -NotePropertyName Platforma -NotePropertyValue $p -Force -PassThru
}
$wynik | Export-Csv -Path $InputFile -NoTypeInformation -Encoding UTF8

Write-Host ""
Write-Host "=== PLATFORMY ===" -ForegroundColor Green
$mapa.Values | Group-Object | Sort-Object Count -Descending |
    ForEach-Object { "{0,-20} {1,5}" -f $_.Name, $_.Count }
Write-Host ""
Write-Host ("Zapisano do: {0}" -f $InputFile)
Write-Host ("Kopia przed zmiana: {0}" -f $kopia) -ForegroundColor DarkGray
