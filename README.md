# po.me — Sevishganlar Chati & Jonli Para Lokatsiyasi

## Imkoniyatlar
- **Sevishganlar uchun maxsus yopiq chat (`po.me`) — Hech narsa bir martalik emas!**
  - Barcha yozishmalar, doimiy rasmlar, doimiy ovozli xabarlar, **"Seni sog‘indim ❤️"** yurak signali va **jonli kayfiyat/status** saqlanadi.
- **Yagona shifrlangan `.pomev` fayl ombori (`POMEV1` Encoder/Decoder)**:
  - Android va iOS'da barcha chatlar, rasmlar va audio xabarlar bitta maxsus `pome_vault.pomev` binar faylida **ChaCha20-Poly1305 AEAD + XOR niqoblash** bilan shifrlanib saqlanadi.
  - 256-bit asosiy kalit **Android Keystore / iOS Keychain** ichida saqlanadi; galereya yoki fayl menejerda ochiq `.jpg`/`.m4a`/`.json` fayllar saqlanmaydi.
  - O(1) tezkor Random-Access indeksi orqali xabar, rasm va audio to‘g‘ridan-to‘g‘ri RAM ga ~1 ms ichida dekodlanadi.
  - Android'da `FLAG_SECURE` yoqilgan (begona ekran yozib olish / skrinshotdan himoya).
- **Faqat Superadmin akkaunt ochadi**: Ochiq ro‘yxatdan o‘tish yo‘q. Superadmin paneli orqali akkaunt ochish, parol almashtirish, bloklash/o‘chirish va ikki kishini **para (sherik)** qilib ulash mumkin.
- **Platformaga mos dizayn**:
  - **Apple (iOS / `.ipa`)**: Original **Apple Liquid Glass** (shaffof refraktiv oyna, `BackdropFilter` blur, specular highlight chekkalar, suzib yuruvchi glass pill menyu).
  - **Android (`.apk`)**: Oddiy, toza va yengil **Material 3** dizayn.
  - Sozlamalarda **Avto / iOS Glass / Android** ko‘rinishini istalgan qurilmada sinab ko‘rish mumkin.
- **Suhbat ichida sherigi (parasi) lokatsiyasini ko‘rib turish**:
  - Ikki kishi yozishmalarda yuqorida sherigining jonli lokatsiya paneli va ochiladigan interaktiv xaritasi ko‘rinib turadi (orasidagi masofa, batareya %, oxirgi yangilanish vaqti, ikkalangiz orasidagi chiziq).
  - 1 bosishda katta xaritaga o‘tish va suhbatga joylashuv pin yuborish mavjud.
- **Doimiy orqa fon lokatsiyasi (faqat telefon butunlay o‘chganda to‘xtaydi)**:
  - **Android**: Foreground Service (`FOREGROUND_SERVICE_LOCATION`), `WAKE_LOCK`, batareya cheklovidan chiqarish (`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`), `autoStartOnBoot: false`, hamda `ShutdownReceiver` (`ACTION_SHUTDOWN` / `QUICKBOOT_POWEROFF`) orqali faqat telefon butunlay o‘chganda to‘xtaydi.
  - **iOS**: `UIBackgroundModes` (`location`, `fetch`, `processing`), `allowsBackgroundLocationUpdates = true`, `pausesLocationUpdatesAutomatically = false` va native `CLLocationManager` significant-change kuzatuvi.

---

## Tez ishga tushirish

### 1. Backend serverni yoqish
```bash
cd /Users/imac/pair_chat/backend
node server.js
```
Yoki qisqa skript orqali:
```bash
/Users/imac/pair_chat/scripts/start_backend.sh
```
- **Standart Superadmin login**:
  - Username: `superadmin`
  - Parol: `SuperAdmin@2026` (kirgach **Sozlamalar -> Parolni almashtirish** orqali o‘zgartirib oling)
- **Server manzili**:
  - Kompyuter / iOS Simulator: `http://127.0.0.1:8080`
  - Android Emulator: `http://10.0.2.2:8080`
  - Haqiqiy telefon (bir Wi-Fi da): `http://<MAC_IP_MANZILI>:8080`

### 2. Flutter muhiti
Flutter SDK `/Users/imac/Development/flutter` papkasiga o‘rnatilgan va `~/.zshrc` ga qo‘shilgan.
Yangi terminal ochib tekshiring:
```bash
flutter --version
```

### 3. iOS `.ipa` va Android `.apk` yig‘ish
- **iOS `.ipa` (Apple Liquid Glass)**:
  - Unsigned `.ipa` (AltStore / Sideloadly / TrollStore uchun):
    ```bash
    /Users/imac/pair_chat/scripts/build_ipa.sh --unsigned
    ```
  - Signed `.ipa` (Xcode + Apple Developer hisobi bilan):
    ```bash
    /Users/imac/pair_chat/scripts/build_ipa.sh
    ```
- **Android `.apk` (Oddiy Material 3)**:
  ```bash
  /Users/imac/pair_chat/scripts/build_apk.sh
  ```
- **GitHub Actions (bulutda avtomatik `.ipa` va `.apk` yig‘ish)**:
  - `.github/workflows/build.yml` tayyor! Loyihani GitHub'ga yuklasangiz, macOS 15 runner'da avtomatik `PairChat-LiquidGlass.ipa` va Ubuntu runner'da `PairChat-Android-APK` tayyorlab beradi (Mac'da Xcode o‘rnatmasdan ham `.ipa` olish mumkin!).
