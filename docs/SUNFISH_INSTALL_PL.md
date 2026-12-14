# iOS 16.7.16 + Bootloader OLED na Google Pixel 4a (`sunfish`)

Kompletny przewodnik uruchomienia Apple iOS 16.7.16 (userland iPhone X `iPhone10,3` na jądrze `xnu-8796`) oraz własnego bare-metalowego bootloadera OLED na Google Pixel 4a (`sunfish`, SM7150).

> [!CAUTION]
> **Zasady bezpieczeństwa — przeczytaj zanim wykonasz jakąkolwiek komendę!**
> 1. **NIGDY** nie flashuj partycji krytycznych: `abl`, `xbl`, `xbl_config`, `tz`, `hyp`, `devcfg`, `rpm`, `aop`, `modem`, `persist`, `fsg`, `fsc`, `modemst1`, `modemst2`, `vbmeta`, `dtbo`.
> 2. **NIGDY** nie blokuj ponownie bootloadera (`fastboot flashing lock`) na zmodyfikowanym systemie — grozi trwałym brickiem.
> 3. **Nie uruchamiaj XNU poniżej 3600 mV** napięcia ogniwa (`fastboot getvar battery-voltage`). Bootloader OLED sam blokuje rozruch poniżej 3600 mV.
> 4. Wgranie systemu iOS nadpisuje partycję `userdata` i **kasuje wszystkie dane Androida**. Zawsze zacznij od backupu partycji.

---

## 1. Wymagane narzędzia w WSL2 (Ubuntu 24.04)

W otwartym terminalu WSL2 Ubuntu zainstaluj zależności kompilacji i narzędzia obrazów dyskowych:

```bash
sudo apt update
sudo apt install -y \
  clang lld llvm gcc lz4 cpio \
  hfsprogs apfs-fuse android-sdk-libsparse-utils \
  rsync curl python3 git
```

*(Na Windows 11 ARM64 narzędzia `adb.exe`, `fastboot.exe` oraz `gh.exe` działają natywnie i `tools/sunfish-install.sh` potrafi z nich korzystać bezpośrednio z poziomu WSL2, nawet bez `usbipd-win`.)*

Opcjonalnie — jeśli chcesz podpinać USB bezpośrednio do WSL2 (np. dla interfejsu sieciowego USB-ECM iOS `192.168.7.2`):

```powershell
# PowerShell jako Administrator:
winget install --exact --id dorssel.usbipd-win
powershell -ExecutionPolicy Bypass -File tools\wsl-attach-pixel.ps1 -Watch
```

---

## 2. Budowanie w chmurze przez GitHub Actions (`build-all-ios16.yml`)

Kompilacja kernela XNU (`xnu-8796`), userlandu iOS oraz `SweetMetal2.bundle` wymaga macOS i Xcode 15.x. Workflow `.github/workflows/build-all-ios16.yml` buduje cały komplet równolegle na runnerach GitHuba:

- `bootloader` (`ubuntu-latest`) — uruchamia testy jednostkowe `shim/test_host.c` i kompiluje wariant RAM oraz `STANDALONE=1` bootloadera OLED.
- `xnu` (`macos-14`) — buduje `kernel.development.sweet`.
- `userland` (`macos-14`) — buduje `dropbearmulti`, `dash`, `toybox`, `wland`, `adspboot`, `venusd`, `btbridge`, `hapticd`, `camisp`, `SunfishAudio.driver`, `vtvenus.dylib` i narzędzia `phone/tools/`.
- `metal2` (`macos-14`) — buduje `SweetMetal2.bundle` (`Turnip` + `metal2vulkan`).

Uruchomienie z poziomu projektu (po wypchnięciu gałęzi `sunfish-bootloader-installer` na swój fork):

```bash
./tools/sunfish-install.sh ci-build --repo TWOJ_LOGIN/ios-sunfish
```

---

## 3. Przygotowanie telefonu i pełny backup

1. Włącz **Odblokowanie OEM** w Ustawieniach programisty Androida i odblokuj bootloader (jednorazowo, czyści dane):
   ```powershell
   adb reboot bootloader
   fastboot flashing unlock
   ```
2. Tymczasowo uruchom recovery z dostępem do `adb root` (np. TWRP / OrangeFox dla `sunfish` przez `fastboot boot recovery.img` — bez flashowania) i wykonaj pełny backup partycji kalibracyjnych oraz startowych:
   ```bash
   ./tools/sunfish-install.sh backup
   ```
   Obrazy trafią do katalogu `../backup/` razem z sumami `SHA256SUMS`. **Nie usuwaj tego katalogu.**

---

## 4. Pobranie firmware, budowa obrazu i instalacja

```bash
# 1. Sprawdzenie środowiska i wykrytego Pixela 4a
./tools/sunfish-install.sh check

# 2. Pobranie IPSW iPhone X (iOS 16.7.16 / 20H392) oraz obrazu fabrycznego Google sunfish
./tools/sunfish-install.sh fetch-firmware

# 3. Budowa partycji HFS+ iOS 16 oraz sparse image bez chunków FILL
./tools/sunfish-install.sh build-root

# 4. Zbudowanie ADT, payloadu SWEETXNU oraz obrazów bootloadera OLED (RAM i boot_b)
./tools/sunfish-install.sh build-boot

# 5. (DESTRUKCYJNE: kasuje dane Androida) Wgranie obrazu root iOS na userdata
./tools/sunfish-install.sh flash-root

# 6. Bezpieczny rozruch z pamięci RAM (nic nie jest flashowane na stałe)
./tools/sunfish-install.sh boot
```

Po potwierdzeniu, że system uruchamia się poprawnie z RAM, możesz opcjonalnie wgrać samodzielny bootloader OLED na slot `boot_b`:

```bash
./tools/sunfish-install.sh flash-bootloader --slot b
```

---

## 5. Obsługa menu bootloadera OLED (`shim/menu.c`)

Przy starcie ekran OLED wyświetla status baterii (`mV`, `%`, prąd `mA`, `CHG`/`BAT`), stan UFS oraz obecność payloadu `SWEETXNU`. Gdy payload jest obecny, zaczyna się **3-sekundowe odliczanie** do automatycznego startu iOS 16 (naciśnięcie dowolnego klawisza zatrzymuje odliczanie).

### Sterowanie
- **Vol+** — w górę / poprzednia strona logów
- **Vol-** — w dół / następna strona logów
- **Power** — zatwierdzenie opcji / przełączenie logu / powrót do menu

### Dostępne opcje
1. **Normal iOS 16 Boot** — standardowy rozruch XNU z argumentami z payloadu.
2. **Safe Mode (no fstab)** — dodaje `sweetnofstab=1` (pomija `/private/etc/fstab`).
3. **Verbose Console** — dodaje `sweetfb_noconsole=0 -v` (logi jądra na żywo na ekranie).
4. **Software / No GPU** — wymusza `sweetgpu=0 sweetmtl=0` (rendering programowy bez Adreno/Metal).
5. **View UFS Logs** — interaktywna przeglądarka logów z końca `userdata` (`SHIMLOG` oraz `XNULOG`).
6. **Hardware Diagnostics** — podgląd na żywo: napięcie/prąd baterii, stan klawiszy `PWR`/`VOL+`/`VOL-`, rejestry PMIC PON, CPU MIDR/MPIDR, adres bufora ramki i `initrd`.
7. **Reboot Normal (Android)** — czyści powód restartu w PMIC (`PON_SOFT_RB_SPARE`) i `IMEM`, po czym restartuje telefon normalnie.
8. **Reboot to Fastboot** — ustawia powód restartu na bootloader i restartuje do `fastboot`.

### Blokada baterii (< 3600 mV)
Jeśli napięcie ogniwa spadnie poniżej **3600 mV**, bootloader zatrzyma automatyczny start z czerwonym ostrzeżeniem:
- **Vol-** — natychmiastowy restart do Fastboot.
- **Przytrzymanie Vol+ + Power przez 2 sekundy** — awaryjne wymuszenie przejścia dalej (widoczny pasek postępu).

---

## 6. Powrót do Androida

W trybie Fastboot rozpakuj oryginalny obraz fabryczny `sunfish-tq3a.230805.001.s2` pobrany przez `fetch-firmware` (w `../restore/factory/`) i uruchom fabryczne `flash-all.bat` / `flash-all.sh`, lub przywróć obrazy z `../backup/`.
