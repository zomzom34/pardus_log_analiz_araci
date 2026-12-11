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
KAYNAK_KLASOR="${LOG_KLASORU:-/var/log}"
LOG_DOSYASI="${VARSAYILAN_LOG:-/var/log/auth.log}"
RAPOR_DIZINI="${RAPOR_KLASORU:-$PROJE_DIZINI/reports}"
GUNLUK_DOSYASI="${ISLEM_LOGU:-$PROJE_DIZINI/logs/islem.log}"
LIMIT="${LISTE_LIMITI:-5}"

# /var/log altinda bulunan analiz edilebilir dosyalari tutan dizi
declare -a BULUNAN_LOGLAR=()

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
    for arac in awk grep sort uniq head date mkdir find mktemp; do
        if ! command -v "$arac" >/dev/null 2>&1; then
            echo "Hata: Gerekli arac bulunamadi -> $arac" >&2
            gunluk_yaz "HATA" "Eksik bagimlilik: $arac"
            return 1
        fi
    done
    gunluk_yaz "BILGI" "Temel bagimlilik kontrolleri basarili."
}

# Log dosyasinin varligini ve okunabilirligini kontrol eder, rapor klasorunu hazirlar
ortam_kontrol() {
    local hedef_log="${1:-$LOG_DOSYASI}"

    if [ ! -e "$hedef_log" ]; then
        echo "Hata: Log dosyasi bulunamadi -> $hedef_log" >&2
        gunluk_yaz "HATA" "Log dosyasi yok: $hedef_log"
        return 1
    fi

    # Bazi sistem loglari standart kullaniciya kapali olabildigi icin okuma iznini ayri kontrol ediyoruz
    if [ ! -r "$hedef_log" ]; then
        echo "Hata: Okuma izni yok -> $hedef_log (sudo veya adm grubu gerekebilir)" >&2
        gunluk_yaz "HATA" "Okuma izni yok: $hedef_log"
        return 1
    fi

    # Rapor klasoru yoksa olusturur, olusmazsa hata ciktisini gunluge yonlendirir
    if ! mkdir -p "$RAPOR_DIZINI" 2>> "$GUNLUK_DOSYASI"; then
        echo "Hata: Rapor klasoru olusturulamadi -> $RAPOR_DIZINI" >&2
        gunluk_yaz "HATA" "Rapor klasoru olusturulamadi: $RAPOR_DIZINI"
        return 1
    fi

    gunluk_yaz "BILGI" "Ortam kontrolu tamamlandi. Kaynak: $hedef_log"
}

# YYYY-AA-GG formatindaki tarih girdisinin gercek bir takvim tarihi olup olmadigini kontrol eder
tarih_gecerli_mi() {
    local tarih="$1"
    if [[ ! "$tarih" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        return 1
    fi
    if ! date -d "$tarih" >/dev/null 2>&1; then
        return 1
    fi
    return 0
}

# /var/log altindaki arsivlenmemis metin log dosyalarini BULUNAN_LOGLAR dizisine ekler
log_dosyalarini_tara() {
    local klasor="${1:-$KAYNAK_KLASOR}"
    local dosya
    BULUNAN_LOGLAR=()

    if [ ! -d "$klasor" ]; then
        echo "Hata: Log klasoru bulunamadi -> $klasor" >&2
        gunluk_yaz "HATA" "Log klasoru yok: $klasor"
        return 1
    fi

    while IFS= read -r -d '' dosya; do
        if [ -r "$dosya" ] && [ -s "$dosya" ]; then
            BULUNAN_LOGLAR+=("$dosya")
        fi
    done < <(
        find "$klasor" -maxdepth 2 -type f \
            \( -name "*.log" -o -name "syslog" -o -name "messages" -o -name "auth.log" \) \
            ! -name "*.gz" ! -name "*.xz" -print0 2>> "$GUNLUK_DOSYASI" | sort -z
    )

    gunluk_yaz "BILGI" "$klasor altinda ${#BULUNAN_LOGLAR[@]} adet okunabilir log bulundu."
}

# Verilen log dosyasini tarih araligi ve anahtar kelimeye gore suzer, sonucu cikti dosyasina yazar
log_suz() {
    local kaynak="$1"
    local baslangic="$2"
    local bitis="$3"
    local anahtar="$4"
    local cikti_dosyasi="$5"
    local gecici_dosya
    local mevcut_yil

    if [ ! -r "$kaynak" ]; then
        echo "Hata: Kaynak dosya okunamiyor -> $kaynak" >&2
        gunluk_yaz "HATA" "Suzme icin kaynak okunamadi: $kaynak"
        return 1
    fi

    if [ -n "$baslangic" ] && ! tarih_gecerli_mi "$baslangic"; then
        echo "Hata: Gecersiz baslangic tarihi -> $baslangic (Beklenen: YYYY-AA-GG)" >&2
        gunluk_yaz "HATA" "Gecersiz baslangic tarihi: $baslangic"
        return 1
    fi

    if [ -n "$bitis" ] && ! tarih_gecerli_mi "$bitis"; then
        echo "Hata: Gecersiz bitis tarihi -> $bitis (Beklenen: YYYY-AA-GG)" >&2
        gunluk_yaz "HATA" "Gecersiz bitis tarihi: $bitis"
        return 1
    fi

    if [ -n "$baslangic" ] && [ -n "$bitis" ] && [[ "$baslangic" > "$bitis" ]]; then
        echo "Hata: Baslangic tarihi bitis tarihinden buyuk olamaz." >&2
        gunluk_yaz "HATA" "Tarih araligi hatali: $baslangic > $bitis"
        return 1
    fi

    gecici_dosya="$(mktemp)" || return 1
    mevcut_yil="$(date '+%Y')"

    # Hem ISO (2026-12-11T...) hem klasik syslog (Dec 11 ...) tarih formatini suzer
    if [ -n "$baslangic" ] || [ -n "$bitis" ]; then
        awk -v bas="$baslangic" -v bit="$bitis" -v yil="$mevcut_yil" '
            BEGIN {
                ay["Jan"]="01"; ay["Feb"]="02"; ay["Mar"]="03"; ay["Apr"]="04";
                ay["May"]="05"; ay["Jun"]="06"; ay["Jul"]="07"; ay["Aug"]="08";
                ay["Sep"]="09"; ay["Oct"]="10"; ay["Nov"]="11"; ay["Dec"]="12";
            }
            {
                satir_tarih = ""
                if ($1 ~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}/) {
                    satir_tarih = substr($1, 1, 10)
                } else if (($1 in ay) && ($2 ~ /^[0-9]+$/)) {
                    satir_tarih = sprintf("%s-%s-%02d", yil, ay[$1], $2)
                }
                if (satir_tarih == "") next
                if (bas != "" && satir_tarih < bas) next
                if (bit != "" && satir_tarih > bit) next
                print
            }
        ' "$kaynak" > "$gecici_dosya"
    else
        cp "$kaynak" "$gecici_dosya"
    fi

    if [ -n "$anahtar" ]; then
        if ! grep -iF -- "$anahtar" "$gecici_dosya" > "$cikti_dosyasi"; then
            # Eslesme olmadiginda grep 1 dondurur; bos cikti uretip akisi devam ettiririz
            : > "$cikti_dosya"
        fi
    else
        mv "$gecici_dosya" "$cikti_dosyasi"
        gecici_dosya=""
    fi

    [ -n "$gecici_dosya" ] && rm -f "$gecici_dosya"
    gunluk_yaz "BILGI" "Log suzme tamamlandi. Kaynak: $kaynak, Bas: ${baslangic:-yok}, Bit: ${bitis:-yok}, Kelime: ${anahtar:-yok}"
}

# Commit 3 asamasinda fonksiyonlari dogrulamak icin gecici calistirma blogu
if ! bagimlilik_kontrol || ! ortam_kontrol "$LOG_DOSYASI"; then
    exit 1
fi

log_dosyalarini_tara "$KAYNAK_KLASOR"
echo "Okunabilir log sayisi: ${#BULUNAN_LOGLAR[@]}"

SUZULMUS_TEST="$(mktemp)"
trap 'rm -f "$SUZULMUS_TEST"' EXIT

if log_suz "$LOG_DOSYASI" "" "" "" "$SUZULMUS_TEST"; then
    echo "Secili log ($LOG_DOSYASI) satir sayisi: $(wc -l < "$SUZULMUS_TEST")"
fi
