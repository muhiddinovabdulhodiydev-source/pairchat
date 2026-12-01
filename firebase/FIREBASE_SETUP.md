# po.me — Firebase Storage ulash bo‘yicha qo‘llanma

`po.me` da barcha **rasmlar**, **ovozli xabarlar** va **shifrlangan `.pomev` zaxira fayllari** **Firebase Storage** da saqlanadi — ustiga-ustak har bir fayl Firebase’ga yuklanishidan **oldin** telefonda `ChaCha20-Poly1305` (`POMEB1` / `POMEV1`) bilan shifrlanadi. Ya’ni Firebase Console’dan ham begona odam rasm yoki ovozni ochib ko‘ra olmaydi!

## 1-usul (Eng oson va ishonchli): Backend orqali Firebase Storage
Bu usulda siz bitta Service Account JSON faylini qo‘yasiz va **ham Android, ham iOS** avtomatik Firebase Storage’ga yozadi:

1. [Firebase Console](https://console.firebase.google.com) ga kiring va yangi loyiha yarating (masalan: `pome-chat`).
2. Chap menyudan **Build -> Storage -> Get started** ni bosib Firebase Storage bucket yarating (masalan: `pome-chat.firebasestorage.app`).
3. **Project Settings (⚙️) -> Service accounts -> Generate new private key** tugmasini bosib JSON faylni yuklab oling.
4. Shu JSON faylni `/Users/imac/pair_chat/firebase/service-account.json` nomi bilan saqlang.
5. Backend serverni quyidagicha ishga tushiring:
```bash
export FIREBASE_STORAGE_BUCKET="pome-chat.firebasestorage.app"
export FIREBASE_SERVICE_ACCOUNT_PATH="/Users/imac/pair_chat/firebase/service-account.json"
/Users/imac/pair_chat/scripts/start_backend.sh
```
Shundan keyin:
- Barcha rasmlar va ovozli xabarlar -> `gs://<bucket>/pome_media/<pairKey>/<mediaId>.pomeb`
- Shifrlangan yagona `.pomev` zaxirasi -> `gs://<bucket>/pome_vaults/<userId>/pome_vault.pomev`
ko‘rinishida to‘g‘ridan-to‘g‘ri **Firebase Storage** da saqlanadi!

## 2-usul: To‘g‘ridan-to‘g‘ri Android/iOS Native Firebase SDK (ixtiyoriy)
1. Firebase Console -> **Add app (Android)** -> Package name: `me.po.pair_chat` -> `google-services.json` ni `/Users/imac/pair_chat/app/android/app/google-services.json` ga qo‘ying.
2. Firebase Console -> **Add app (iOS)** -> Bundle ID: `me.po.pairChat` -> `GoogleService-Info.plist` ni `/Users/imac/pair_chat/app/ios/Runner/GoogleService-Info.plist` ga qo‘ying.
3. Firebase Storage -> **Rules** bo‘limiga [storage.rules](storage.rules) faylidagi qoidalarni joylashtiring.
4. Ilova avtomatik native `firebase_storage` SDK ni aniqlaydi va to‘g‘ridan-to‘g‘ri Firebase Storage bilan ishlaydi!
