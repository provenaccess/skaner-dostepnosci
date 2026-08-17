# Skaner dostępności z warstwą weryfikacji

System, który przetworzył **1 950 domen** w Chicago i Toronto i zmierzył
z nich **1 554 witryny** — oraz **pięć niezależnych testów**, które sprawdziły,
czy jego wynikom można ufać. Testy wykryły trzy klasy błędnych danych, w tym
takie, które skaner raportował jako **poprawne pomiary**.

Arytmetyka zbioru domyka się jawnie: 1 950 − 351 odrzuconych − 45 nieudanych
przebiegów = 1 554 zmierzone.

Wyniki opublikowane na [provenaccess.com](https://provenaccess.com).
Wynik potwierdził niezależnie zastępca dyrektora WebAIM, autor badania
referencyjnego, z którym porównywałem dane.

Analiza wyników w SQL:
[analiza-dostepnosci-sql](https://github.com/provenaccess/analiza-dostepnosci-sql).

---

## Dlaczego to repozytorium zawiera tylko kod

Zbiór wynikowy zawiera **915 adresów e-mail i 1320 numerów telefonu**
prawdziwych firm, pochodzących z OpenStreetMap. Nie publikuję ich:

- kwestia redystrybucji na licencji ODbL pozostaje u mnie nierozstrzygnięta,
- masowa publikacja danych kontaktowych nie jest potrzebna, żeby pokazać kod.

W repozytorium są więc same skrypty. Statystyki zbiorcze są w raporcie
na stronie.

---

## Co tu jest

### Pozyskanie i pomiar

| Skrypt | Rola |
|---|---|
| `Get-Domains.ps1` | Pobiera adresy firm z OpenStreetMap przez Overpass API. Dzieli duże obszary na kwadraty, bo publiczny serwer zrywa zbyt ciężkie zapytania. Dobór segmentu oparty na statystykach pozwów ADA. |
| `Zbadaj-Strone.ps1` | Ocenia stronę na **drzewie dostępności**, nie na surowym HTML — czyli na tym, co dostaje czytnik ekranu. Nazwy elementów są już wyliczone przez przeglądarkę, elementy ukryte pomijane. |
| `Pobierz-Wyrenderowane.ps1` | Renderuje strony przez Chrome DevTools Protocol. Bez tego witryny w React zwracają pustą skorupę. |
| `Sprawdz-Axe.ps1` | Wstrzykuje silnik axe-core firmy Deque i porównuje jego werdykt z moim własnym. |
| `Wyczysc-Adresy.ps1` | Odsiewa adresy osobowe od firmowych. |
| `Add-Platforma.ps1` | Rozpoznaje platformę CMS witryny. |

### Weryfikacja — pięć niezależnych testów

Zasada wspólna: **żaden z tych testów nie korzysta z kodu skanera.**
Sprawdzanie własnej pracy tą samą logiką powiela błąd, zamiast go wykryć.

| Skrypt | Co sprawdza | Co znalazł |
|---|---|---|
| `Test-Rzetelnosc.ps1` | Fałszywe alarmy **oraz** fałszywe przeoczenia. Logika napisana od nowa, innymi wzorcami. | Liczba zaniżona jest tak samo nierzetelna jak zawyżona — drugiego kierunku wcześniej nie badałem wcale. |
| `Sprawdz-Axe.ps1` | Zgodność z niezależnym silnikiem. | Na 1 554 witrynach zgodność werdyktu **80,8%**: 109 przypadków wykrył wyłącznie axe-core, 23 wyłącznie mój detektor. Tam, gdzie się różniły, opublikowałem liczbę axe. |
| `Test-Tozsamosc.ps1` | Czy domena nadal należy do firmy podanej w OSM. | **6 domen na 1 133** wygasło i zostało przejętych przez osoby trzecie. Każda trafiłaby do zestawienia jako restauracja z naruszeniami. |
| `Test-Skrajne.ps1` | Rekordy o najwyższych wynikach, przeliczone osobnym kodem. | Dominacja jednej kategorii w skrajnościach zwykle oznacza wadę detektora, a nie stan rzeczywisty. |
| `Test-Wlamanie.ps1` | Witryny z wstrzykniętym spamem. | Wykluczane z badania zamiast liczenia jako naruszenia dostępności. Wymagane **dwa niezależne sygnały** — nikomu nie zgłaszam włamania, którego nie było. |

### Raportowanie

| Skrypt | Rola |
|---|---|
| `Policz-Wyniki.ps1` | Liczy **wszystkie** liczby do raportu z jednego źródła, jednym poleceniem. Ręcznie składane liczby raz już kosztowały błędny nagłówek. |
| `New-Raport.ps1`, `Wydaj-Probke.ps1` | Generowanie raportu i próbek. |

---

## Trzy klasy błędnych danych, które wykryły testy

8 sierpnia 2026 trzy razy w ciągu jednego dnia zapisałem **brak wyniku jako
wynik**:

1. **Strony renderowane JavaScriptem** zwracały pustą strukturę — 202 działające
   witryny dostały werdykt „praktycznie pusta".
2. **Weryfikacja renderowania zgłaszała powodzenie** dla stron, które się nie
   wczytały, i zapisywała zero naruszeń jako wynik badania.
3. **12 „odzyskanych" witryn okazało się stroną błędu certyfikatu samej
   przeglądarki.** Mierzony był komunikat przeglądarki, policzony jako treść
   restauracji.

Wspólna przyczyna: mierzyłem stronę, nie wiedząc, czym ona jest.

**Wprowadzone rozwiązanie.** Żaden rekord nie wchodzi do statystyk bez trzech
rzeczy: kodu odpowiedzi HTTP, adresu końcowego i jawnego werdyktu. Rekordy
odrzucone są klasyfikowane według przyczyny, a nie usuwane po cichu.

Z 1 950 zebranych domen do pomiaru zakwalifikowałem 1 599, czyli 82%.
Pozostałe 351 odrzuciłem z zapisaną przyczyną.

---

## Czego ten projekt nie dowodzi

Testy automatyczne obejmują może jedną trzecią wytycznych WCAG 2.1 AA.
Pułapki klawiaturowe, kolejność fokusa, to czy tekst alternatywny rzeczywiście
cokolwiek mówi — tego maszyna nie oceni i axe też nie. Każda liczba w raporcie
jest **dolną granicą**, nie górną.

Nie jestem audytorem dostępności i nie mam certyfikatu w tej dziedzinie.

---

## Uruchomienie

Wymagany PowerShell 5.1 lub nowszy oraz przeglądarka oparta na Chromium
(port debugowania CDP).

```powershell
.\Get-Domains.ps1 -Miasto chicago -Rodzaj gastronomia
.\Zbadaj-Strone.ps1 -InputFile chicago-gastro.txt -OutputFile wynik.csv
.\Sprawdz-Axe.ps1  -InputFile wynik.csv
.\Test-Rzetelnosc.ps1 -InputFile wynik.csv
.\Policz-Wyniki.ps1
```

Pliki `.ps1` są **czystym ASCII** — PowerShell 5.1 czyta skrypty jako ANSI
i każdy znak spoza ASCII cicho psuje kod.

---

## Uwagi techniczne

- **Overpass API** regularnie zwraca 504. Skrypt przełącza się na serwery
  lustrzane i dzieli zapytanie na mniejsze obszary.
- **Długi przebieg** wymaga restartu przeglądarki co N stron i progu wolnej
  pamięci — inaczej proces pada w połowie. Zapis częściowy co 20 rekordów,
  z możliwością wznowienia.
- **Nakładki i banery cookies** zasłaniały stronę narzędziu na jednej czwartej
  witryn. Są zdejmowane przed pomiarem.
- **Formatowanie liczb** wymuszone na kulturze niezależnej od ustawień
  systemu — polski przecinek dziesiętny psuje zapytania do API i raporty.
