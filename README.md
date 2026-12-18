# Pardus Log Analiz ve Raporlama Aracı

Pardus üzerinde `/var/log` altındaki sistem ve güvenlik günlüklerini (`auth.log`, `syslog` vb.) analiz edip özet rapor çıkaran Bash tabanlı yönetim aracı. Başarısız oturum denemelerini, en çok deneme yapan IP adreslerini, hedef alınan kullanıcıları ve sık görülen hata kayıtlarını komut satırı (`CLI`), `whiptail` (`TUI`) veya `yad` (`GUI`) üzerinden incelemeyi sağlar.

**Tanıtım Videosu:** Eklenecek

## Neler Yapıyor?

- `/var/log` altındaki okunabilir log dosyalarını listeleme ve seçme
- Başarısız giriş denemelerini sayma (`Failed password`, `Invalid user`, `authentication failure` vb.)
- En çok deneme yapan IP adreslerini ve en çok hedef alınan kullanıcıları sıralama
- Tarih ve işlem numarası kısımlarını temizleyerek en sık tekrar eden hataları gruplama
- Dosya boyutu ve son güncelleme tarihini özet raporda gösterme
- Tarih aralığına ve anahtar kelimeye göre süzme
- Özet raporu `reports/` klasörüne tarih-saat damgalı `.txt` olarak kaydetme
- `crontab` üzerinden otomatik rapor görevini ekleyip kaldırma ve durumunu kontrol etme
- İşlem ve hata kayıtlarını `logs/islem.log` dosyasına tarih bilgisiyle yazma
- **CLI**, **TUI (`whiptail`)** ve **GUI (`yad`)** olmak üzere üç farklı arayüzde çalışma

## Kurulum ve Gereksinimler

Pardus üzerinde gerekli paketler:
- `rsyslog` (`/var/log/auth.log` ve `/var/log/syslog` dosyaları için)
- `whiptail` (terminal arayüzü için)
- `yad` (grafik arayüz için)
- `cron` (zamanlanmış raporlar için)

Paket kurulumu ve indirme:

```bash
sudo apt update
sudo apt install -y rsyslog whiptail yad cron
sudo systemctl enable --now rsyslog

git clone https://github.com/zomzom34/pardus_log_analiz_araci.git
cd pardus_log_analiz_araci
chmod +x src/log_analyzer.sh
```

> **Yetki Notu:** `/var/log/auth.log` ve `/var/log/syslog` dosyalarını okumak için betiği `sudo` (GUI için `sudo -E`) ile çalıştırabilir veya kullanıcınızı `adm` grubuna ekleyebilirsiniz:
> ```bash
> sudo usermod -aG adm "$USER"
> ```

## Ayar Dosyası (`config/analyzer.conf`)

Varsayılan log yolu, rapor ve günlük klasörleri, liste limiti ve cron zamanlaması `config/analyzer.conf` içinden okunur:

```bash
LOG_KLASORU="/var/log"
VARSAYILAN_LOG="/var/log/auth.log"
RAPOR_KLASORU="${PROJE_DIZINI:-$HOME/log_analiz_araci}/reports"
ISLEM_LOGU="${PROJE_DIZINI:-$HOME/log_analiz_araci}/logs/islem.log"
LISTE_LIMITI=5
CRON_ZAMANI="0 * * * *"
```

## Kullanım

### 1. Komut Satırı (CLI)

Yardım ve parametre listesi:
```bash
./src/log_analyzer.sh --yardim
```

Okunabilir logları listeleme:
```bash
sudo ./src/log_analyzer.sh --liste
```

Log analizi, filtreleme ve dosyaya rapor kaydetme:
```bash
sudo ./src/log_analyzer.sh --log /var/log/auth.log --baslangic 2026-12-01 --bitis 2026-12-18 --kelime sshd --rapor
```

Cron işlemleri:
```bash
./src/log_analyzer.sh --cron-ekle "0 * * * *"
./src/log_analyzer.sh --cron-durum
./src/log_analyzer.sh --cron-kaldir
```

![CLI auth.log Analizi](screenshots/cli_auth.png)

![CLI syslog Analizi](screenshots/cli_syslog.png)

### 2. Terminal Arayüzü (TUI - `whiptail`)

```bash
sudo ./src/log_analyzer.sh --tui
```

Terminal menüsünden log seçimi, tarih/kelime filtresi, analiz, rapor kaydetme ve cron yönetimi yapılabilir.

![TUI Ana Menü](screenshots/tui.png)

### 3. Grafik Arayüz (GUI - `yad`)

```bash
sudo -E ./src/log_analyzer.sh --gui
```

Tek pencere üzerinden dosya seçimi, takvimli tarih filtresi, anahtar kelime, rapor kaydetme ve cron yönetimi pencerelerine erişilebilir.

![GUI Ana Ekran](screenshots/gui1.png)

![GUI Cron Yönetimi](screenshots/gui2.png)

![GUI Cron Durumu](screenshots/gui3.png)

## Zorunlu Özellikler Tablosu

| No | Özellik | Açıklama | Dosya | Satır |
|----|---------|----------|-------|-------|
| 1 | Üç çalışma kipi | CLI (`--cli`), TUI (`--tui`, `whiptail`) ve GUI (`--gui`, `yad`) parametreyle seçilir | `src/log_analyzer.sh` | `492-781`, `783-914` |
| 2 | Cron ile zamanlama | `--rapor` görevini crontab'a ekler, sorgular ve kaldırır | `src/log_analyzer.sh` | `357-436` |
| 3 | Günlük (log) tutma | İşlemler ve hatalar tarih bilgisiyle `>>` ve `2>>` ile `islem.log` dosyasına yazılır | `src/log_analyzer.sh` | `44-51`, `83`, `118`, `339`, `347`, `401-430` |
| 4 | Fonksiyonlar | Kod 24 adet fonksiyona bölünmüştür (`gunluk_yaz`, `log_suz`, `analiz_akisi_calistir`, `main` vb.) | `src/log_analyzer.sh` | `44-914` |
| 5 | Koşul ve döngüler | `if`, `case`, `for` ve `while` yapıları kullanılmıştır | `src/log_analyzer.sh` | `if`: `9`, `56`, `69`; `case`: `567`, `615`, `676`, `797`, `880`, `888`; `for`: `55`, `499`, `894`; `while`: `111`, `226`, `256`, `287`, `796` |
| 6 | Dizi | Bulunan loglar (`BULUNAN_LOGLAR`), cron alanları (`parcalar`) ve menü listeleri (`secenekler`) dizilerde tutulur | `src/log_analyzer.sh` | `40`, `103`, `377`, `493` |
| 7 | Pipe zinciri | IP çıkarma, hedef kullanıcı bulma ve hata gruplamada 6 aşamalı pipe zincirleri kullanılmıştır | `src/log_analyzer.sh` | `213-218`, `239-248`, `268-278` |
| 8 | Düzenli ifade | Tarih doğrulama (`=~`), IP ayıklama (`grep -oE`), hata/kullanıcı temizleme (`sed -E`, `sed -nE`) ve tarih süzme (`awk`) | `src/log_analyzer.sh` | `94`, `164-176`, `214`, `240-244`, `268-274` |
| 9 | Ayarlar | Varsayılan yollar, liste limiti ve cron ayarı `analyzer.conf` dosyasından okunur | `config/analyzer.conf`<br>`src/log_analyzer.sh` | `1-10`<br>`6-20` |
| 10 | Hata kontrolü | Eksik bağımlılık, dosya yokluğu, okuma izni eksikliği, geçersiz tarih/cron ve hatalı parametre kontrolü | `src/log_analyzer.sh` | `53-98`, `132-154`, `359-393`, `595`, `714`, `811-875` |
