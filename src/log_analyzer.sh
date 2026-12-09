#!/usr/bin/env bash

# Betik farkli bir klasorden calistirilsa bile proje kokunu dogru bulmak icin yol hesabi
BETIK_DIZINI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJE_DIZINI="$(cd "$BETIK_DIZINI/.." && pwd)"
AYAR_DOSYASI="$PROJE_DIZINI/config/analyzer.conf"

# Ayar dosyasi varsa icindeki degiskenleri yukler yoksa asagidaki varsayilanlar kullanilir
if [ -f "$AYAR_DOSYASI" ]; then
    # shellcheck source=/dev/null
    source "$AYAR_DOSYASI"
fi

# Varsayilan dosya ve klasor yollarini tanimlar
LOG_DOSYASI="${VARSAYILAN_LOG:-/var/log/syslog}"
RAPOR_DIZINI="${RAPOR_KLASORU:-$PROJE_DIZINI/reports}"
GUNLUK_DOSYASI="${ISLEM_LOGU:-$PROJE_DIZINI/logs/islem.log}"
LIMIT="${LISTE_LIMITI:-5}"

# Yapilan islemleri ve hatalari saat-dakika-saniye bilgisiyle islem.log dosyasina yazar
gunluk_yaz() {
    local seviye="$1"
    local mesaj="$2"
    # Gunluk klasoru henuz yoksa hata vermeden olusturur
    mkdir -p "$(dirname "$GUNLUK_DOSYASI")"
    printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$seviye" "$mesaj" >> "$GUNLUK_DOSYASI"
}

# Analiz sirasinda kullanacagimiz temel komutlarin sistemde kurulu olup olmadigina bakar
bagimlilik_kontrol() {
    local arac
    for arac in awk grep sort uniq head date mkdir; do
        if ! command -v "$arac" >/dev/null 2>&1; then
            echo "Hata: Gerekli arac bulunamadi -> $arac" >&2
            gunluk_yaz "HATA" "Eksik bagimlilik: $arac"
            exit 1
        fi
    done
    gunluk_yaz "BILGI" "Temel bagimlilik kontrolleri basarili."
}

# Log dosyasinin varligini ve okunabilirligini kontrol eder, rapor klasorunu hazirlar
ortam_kontrol() {
    if [ ! -e "$LOG_DOSYASI" ]; then
        echo "Hata: Log dosyasi bulunamadi -> $LOG_DOSYASI" >&2
        gunluk_yaz "HATA" "Log dosyasi yok: $LOG_DOSYASI"
        exit 1
    fi

    # Bazi sistem loglari standart kullaniciya kapali olabildigi icin okuma iznini ayri kontrol ediyoruz
    if [ ! -r "$LOG_DOSYASI" ]; then
        echo "Hata: Log dosyasi okunamiyor (izin gerekli) -> $LOG_DOSYASI" >&2
        gunluk_yaz "HATA" "Okuma izni yok: $LOG_DOSYASI"
        exit 1
    fi

    # Rapor klasoru yoksa olusturur, olusmazsa hata ciktisini gunluge yonlendirir
    if ! mkdir -p "$RAPOR_DIZINI" 2>> "$GUNLUK_DOSYASI"; then
        echo "Hata: Rapor klasoru olusturulamadi -> $RAPOR_DIZINI" >&2
        gunluk_yaz "HATA" "Rapor klasoru olusturulamadi: $RAPOR_DIZINI"
        exit 1
    fi

    gunluk_yaz "BILGI" "Ortam kontrolu tamamlandi. Kaynak: $LOG_DOSYASI"
}

# Kontrolleri sirayla calistirr ve herhangi birinde hata cikarsa betik erken sonlanir
bagimlilik_kontrol
ortam_kontrol
echo "Kontroller basarili. Log kaynagi: $LOG_DOSYASI"
