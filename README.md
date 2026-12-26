<img width="1024" height="434" alt="Auto-APT-Update" src="https://github.com/user-attachments/assets/cacbb0a6-2590-408b-9c81-21213a5e7cf0" />

<h1 align="center">🚀 Auto-APT-Update</h1>
<p align="center">Debian, Ubuntu va Kali Linux uchun avtomatik yangilash, disk nazorati va xavfsizlik auditi.</p>

## Imkoniyatlar

| Vazifa | Ishlash tartibi |
| --- | --- |
| APT | Har soatda yangilanishlarni tekshiradi va o‘rnatadi. Yangilanish bo‘lsa, `autoremove` va `autoclean` ham bajariladi. |
| Flatpak va Snap | O‘rnatilgan bo‘lsa, yangilashga urinadi. |
| Disk | Yangilashdan avval bo‘sh joyni tekshiradi; bo‘limlar va hajmi eng katta 20 ta APT paketi haqida log yozadi. |
| Locate | `updatedb` mavjud bo‘lsa, bazani kuniga bir marta yangilaydi. |
| Xavfsizlik auditi | Dushanba 12:30 da beshta vosita bilan tekshiruv boshlaydi va alohida bildirishnoma yuboradi. |
| Loglar | Loyiha logi va systemd journal uchun 5 kunlik tozalash muddatidan foydalanadi. |

Paket hajmlari taxminiy bo‘lib, dasturning qanchalik ishlatilishini ko‘rsatmaydi. Skript dasturlarni ishlatilish chastotasiga qarab o‘chirmaydi. Biroq APT `autoremove` va `dist-upgrade` jarayonida paketlar olib tashlanishi mumkin.

## O‘rnatish

`sudo` huquqiga ega oddiy foydalanuvchi sifatida ishga tushiring:

```bash
git clone https://github.com/Yescrypt/Auto-Apt-Update.git
cd Auto-Apt-Update
bash main.sh
```

O‘rnatuvchi zarur paketlarni APT orqali o‘rnatadi, root cron jadvalini va grafik sessiya bildirishnomalari uchun monitorni sozlaydi. Xavfsizlik vositalari ham o‘rnatiladi: `lynis`, `chkrootkit`, `rkhunter`, `clamav`, `clamav-freshclam` va `aide`. Ularning paketlari o‘zlarining qo‘shimcha xizmatlari yoki jadvallarini ham sozlashi mumkin.

O‘rnatish vaqtida terminalda joriy bosqich va mavjud bo‘lsa paket nomi ko‘rsatiladi. APT xatosi yuz bersa, uning to‘liq chiqishi chiqariladi. Ranglarni o‘chirish uchun `NO_COLOR=1 bash main.sh` dan foydalaning.

Mavjud o‘rnatishni yangilash uchun loyiha katalogida `git pull` bajaring va `bash main.sh`ni qayta ishga tushiring. `security-audit.sh` fayli `main.sh` bilan bir katalogda bo‘lishi kerak.

## Xavfsizlik auditi

| Vosita | Vazifasi |
| --- | --- |
| Lynis | Tizimning xavfsizlik sozlamalarini tekshiradi. |
| chkrootkit va rkhunter | Rootkit va boshqa shubhali holatlarning alomatlarini qidiradi. |
| ClamAV | `/home` fayl tizimidagi fayllarni zararli dastur imzolari bo‘yicha tekshiradi. |
| AIDE | Fayllarni oldindan yaratilgan ishonchli baza bilan taqqoslaydi. |

Audit kompyuter va cron ishlab turgan paytda **dushanba 12:30 da mahalliy vaqt bilan** boshlanadi. Kompyuter o‘chiq bo‘lsa, o‘tkazib yuborilgan ish keyin avtomatik bajarilmaydi. Grafik bildirishnomalar uchun faol foydalanuvchi sessiyasi va DBus kerak.

Bildirishnomada aniqlangan ogohlantirishlar va tekshiruv xatolari qisqacha ko‘rsatiladi. Xulosa ma’lum chiqish matnlari va kodlariga asoslanadi, shuning uchun barcha topilmalarni ajrata olmasligi mumkin. Xato ogohlantirishlar uchraydi; tekshiruv tugashi tizim xavfsizligini kafolatlamaydi. Xavfsizlik tekshiruvi topilmalarni avtomatik tuzatmaydi yoki o‘chirmaydi.

ClamAV boshqa o‘rnatilgan fayl tizimlariga va simvolli havolalarga o‘tmaydi. Imzo bazasi `clamav-freshclam` orqali yangilanadi; baza mavjud bo‘lmasa tekshiruv xato beradi. Katta `/home` katalogini tekshirish uzoq davom etishi mumkin.

AIDE ishlashi uchun administrator avval ishonchli tizimda bazani yaratib, tekshirib faollashtirishi kerak. Batafsil: `man aideinit` va `man aide.wrapper`. Bazani tekshirmasdan avtomatik yangilash mavjud o‘zgarishlarni yashirishi mumkin. Paket yangilanishlaridan keyin qonuniy o‘zgarishlar ham ogohlantirishga sabab bo‘ladi.

### Natijalarni ko‘rish

```bash
# Yangilanish va disk hisoboti
tail -f /var/log/apt-cron.log

# Xavfsizlik hisobotlari ro‘yxati
sudo ls -lt /var/log/apt-update-security/

# Tanlangan hisobot
sudo less /var/log/apt-update-security/HISOBOT_NOMI

# Xavfsizlik tekshiruvini qo‘lda boshlash
sudo /usr/local/bin/apt-security-audit.sh
```

Xavfsizlik hisobotlari faqat root o‘qiy oladigan katalogda saqlanadi; 90 kundan eskilari keyingi auditda tozalanadi. Lynis o‘zining qo‘shimcha log va hisobotlarini ham yaratishi mumkin.

## Locate bazasi

`updatedb` mavjud bo‘lmasa, bu qadam o‘tkazib yuboriladi. Debian yoki Ubuntu’da `sudo apt install plocate` bilan o‘rnatish mumkin. Xato bo‘lsa, skript keyingi ishga tushishda qayta urinadi; boshqa tizim xizmatlari ham bazani yangilashi mumkin.
