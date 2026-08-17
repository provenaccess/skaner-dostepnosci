<#
    Uruchom-Po-Tozsamosci.ps1

    Czeka, az skonczy sie sprawdzanie tozsamosci, i dopiero wtedy generuje
    raport - w obu jezykach.

    Po co: raport wygenerowany przed sprawdzeniem tozsamosci zawiera domeny
    przejete po zamknieciu firm i podaje je jako restauracje z naruszeniami
    dostepnosci. Ten skrypt pilnuje kolejnosci, gdy nikt nie siedzi przy
    komputerze.
#>

[CmdletBinding()]
param(
    [string]$Katalog = "C:\Users\Administrator\Downloads\a11y-leads",
    [int]$MaksMinut = 90
)

$ErrorActionPreference = "Continue"
Set-Location $Katalog

$koniec = (Get-Date).AddMinutes($MaksMinut)
Write-Host ("Czekam na zakonczenie sprawdzania tozsamosci (limit {0} min)..." -f $MaksMinut)

while ((Get-Date) -lt $koniec) {
    $p = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
         Where-Object { $_.CommandLine -like '*Test-Tozsamosc*' }
    if (-not $p) { break }
    Start-Sleep -Seconds 30
}

if (-not (Test-Path "tozsamosc.csv")) {
    Write-Host "BRAK tozsamosc.csv - nie generuje raportu, zeby nie opublikowac smieci." -ForegroundColor Red
    return
}

$odrz = @(Import-Csv tozsamosc.csv -Encoding UTF8 | Where-Object { $_.Werdykt -eq 'odrzucona' })
Write-Host ("Sprawdzanie tozsamosci zakonczone. Domen odrzuconych: {0}" -f $odrz.Count) -ForegroundColor Yellow
Write-Host ""

foreach ($jez in @("en","pl")) {
    Write-Host ("--- raport {0} ---" -f $jez) -ForegroundColor Cyan
    & .\New-Raport.ps1 -InputFile raport-chicago.csv -Miasto "Chicago" `
        -Jezyk $jez -PlikTozsamosci tozsamosc.csv
    Write-Host ""
}

Write-Host "Gotowe. Raporty czekaja." -ForegroundColor Green
