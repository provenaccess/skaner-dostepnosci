# Czytaj-Pdf.ps1 - wyciaga tekst z PDF-a i naprawia polskie znaki.
#
# Uzycie:
#   .\Czytaj-Pdf.ps1 -Plik "C:\sciezka\dokument.pdf"
#   .\Czytaj-Pdf.ps1 -Plik "dokument.pdf" -Wyjscie "tekst.txt"
#
# Wymaga pdftotext.exe - jest w Git for Windows (mingw64\bin), nic nie trzeba
# instalowac. Jesli PDF jest zbudowany z obrazkow, tekstu nie bedzie wcale i
# skrypt to powie - wtedy jedyna droga jest otworzyc plik w przegladarce
# i patrzec na strony.
#
# UWAGA: ten plik musi byc czysto ASCII (PowerShell 5.1 czyta skrypty jako ANSI).
# Polskie znaki wstawiamy przez kody, nigdy doslownie.

param(
    [Parameter(Mandatory=$true)][string]$Plik,
    [string]$Wyjscie,
    [switch]$BezNaprawy
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $Plik)) {
    Write-Host "Nie ma takiego pliku: $Plik" -ForegroundColor Red
    exit 1
}
$Plik = (Resolve-Path -LiteralPath $Plik).Path

$exe = Get-Command pdftotext -ErrorAction SilentlyContinue
if (-not $exe) {
    $kandydat = "C:\Program Files\Git\mingw64\bin\pdftotext.exe"
    if (Test-Path $kandydat) { $exe = $kandydat } else {
        Write-Host "Brak pdftotext.exe. Zainstaluj Git for Windows albo poppler." -ForegroundColor Red
        exit 1
    }
} else { $exe = $exe.Source }

if (-not $Wyjscie) { $Wyjscie = [System.IO.Path]::ChangeExtension($Plik, ".txt") }

$tmp = [System.IO.Path]::GetTempFileName()
& $exe -enc UTF-8 -layout -q $Plik $tmp 2>&1 | Out-Null
if (-not (Test-Path $tmp)) {
    Write-Host "pdftotext nic nie zwrocil." -ForegroundColor Red
    exit 1
}
$tekst = Get-Content -LiteralPath $tmp -Raw -Encoding UTF8
Remove-Item $tmp -Force
if ($null -eq $tekst) { $tekst = "" }

$przedNaprawa = $tekst

if (-not $BezNaprawy) {
    # Znaki sterujace, ktore pdftotext zostawia w miejscu polskich liter przy
    # fontach bez poprawnej mapy ToUnicode. Te podstawienia sa jednoznaczne -
    # zaden z tych kodow nie ma prawa wystapic w normalnym tekscie.
    $mapa = @{
        [char]0x05 = [char]0x0105  # a z ogonkiem
        [char]0x07 = [char]0x0107  # c z kreska
        [char]0x19 = [char]0x0119  # e z ogonkiem
        [char]0x06 = [char]0x015B  # s z kreska
        [char]0x0E = [char]0x017C  # z z kropka
        [char]0x0F = [char]0x017A  # z z kreska
        [char]0x0B = [char]0x0142  # l z kreska
        [char]0x10 = [char]0x0144  # n z kreska
        [char]0x11 = [char]0x00F3  # o z kreska
        [char]0x0C = "`n"          # podzial strony
    }
    foreach ($k in $mapa.Keys) { $tekst = $tekst.Replace($k, $mapa[$k]) }

    # Podstawienia liter ASCII w miejsce polskich. Stosujemy WYLACZNIE te,
    # ktore nie moga trafic w poprawny wyraz. Nawias kwadratowy i klamra nie
    # wystepuja w srodku slowa, wielkie E na koncu slowa tez nie.
    # Reguly "B lub C w srodku slowa to l z kreska" NIE MA celowo - zepsulaby
    # ManyChat, Metricool i kazda inna angielska nazwe.
    $bezpieczne = @(
        @("(?<=\p{L})\[(?=\p{L})",  [string][char]0x015B),  # s z kreska
        @("(?<=\p{L})\}(?=\p{L})",  [string][char]0x017C),  # z z kropka
        @("(?<=\p{Ll})E\b",         [string][char]0x0144),  # n z kreska
        @([string][char]0x00B3,     [string][char]0x2192)   # strzalka w prawo
    )
    foreach ($r in $bezpieczne) { $tekst = [regex]::Replace($tekst, $r[0], $r[1]) }
}

$tekst | Set-Content -LiteralPath $Wyjscie -Encoding UTF8

# Diagnostyka - zeby bylo widac, czy odczyt sie udal, a nie zgadywac.
$znakow    = $tekst.Length
$polskich  = ([regex]::Matches($tekst, "[" + [char]0x0105 + [char]0x0107 + [char]0x0119 + [char]0x0142 + [char]0x0144 + [char]0x00F3 + [char]0x015B + [char]0x017A + [char]0x017C + "]")).Count
$naprawione = 0
foreach ($ch in $przedNaprawa.ToCharArray()) {
    if ([int]$ch -lt 32 -and [int]$ch -ne 10 -and [int]$ch -ne 13 -and [int]$ch -ne 9) { $naprawione++ }
}
$dziwnych = ([regex]::Matches($tekst, "[\x00-\x08\x0B\x0E-\x1F]")).Count

Write-Host ""
Write-Host ("Plik wyjsciowy : {0}" -f $Wyjscie)
Write-Host ("Znakow tekstu  : {0}" -f $znakow)
Write-Host ("Polskich liter : {0}" -f $polskich)
Write-Host ("Naprawionych   : {0}" -f $naprawione)
if ($dziwnych -gt 0) {
    Write-Host ("Nierozpoznanych znakow sterujacych: {0} - font ma wlasne kodowanie," -f $dziwnych) -ForegroundColor Yellow
    Write-Host "  uzupelnij mape w skrypcie albo obejrzyj PDF w przegladarce." -ForegroundColor Yellow
}
if ($znakow -lt 200) {
    Write-Host ""
    Write-Host "TEKSTU PRAKTYCZNIE NIE MA - to PDF zlozony z obrazkow." -ForegroundColor Yellow
    Write-Host "Jedyna droga: otworzyc plik w przegladarce i obejrzec strony." -ForegroundColor Yellow
}
Write-Host ""
