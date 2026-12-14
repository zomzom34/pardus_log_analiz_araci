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
VARSAYILAN_CRON="${CRON_ZAMANI:-0 * * * *}"

# Crontab satirlarini ayirt etmek icin kullanilan etiket
CRON_ETIKETI="# log_analiz_araci"
BETIK_YOLU="$BETIK_DIZINI/$(basename "${BASH_SOURCE[0]}")"

declare -a BULUNAN_LOGLAR=()
BASARISIZ_DESEN='(Failed password|Invalid user|authentication failure|FAILED LOGIN|incorrect password)'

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
    for arac in awk grep sort uniq head date mkdir find mktemp sed wc tr; do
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

tarih_gecerli_mi() {
    local tarih="$1"
    if [[ ! "$tarih" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        return 1
    fi
    date -d "$tarih" >/dev/null 2>&1
}

log_dosyalarini_tara() {
    local klasor="${1:-$KAYNAK_KLASOR}"
    local dosya
    BULUNAN_LOGLAR=()

    if [ ! -d "$klasor" ]; then
        echo "Hata: Log klasoru bulunamadi -> $klasor" >&2
        gunluk_yaz "HATA" "Log klasoru yok: $klasor"
        return 1
    fi

    while IFS= read -r dosya; do
        if [ -r "$dosya" ] && [ -s "$dosya" ]; then
            BULUNAN_LOGLAR+=("$dosya")
        fi
    done < <(
        find "$klasor" -maxdepth 2 -type f \
            \( -name "*.log" -o -name "syslog" -o -name "messages" -o -name "auth.log" \) \
            ! -name "*.gz" ! -name "*.xz" 2>> "$GUNLUK_DOSYASI" | sort
    )

    gunluk_yaz "BILGI" "$klasor altinda ${#BULUNAN_LOGLAR[@]} adet okunabilir log bulundu."
}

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

    # Hem ISO (2026-12-11T...) hem de klasik syslog (Dec 11 ...) tarihlerini yakalar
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
        if ! grep -iF -- "$anahtar" "$gecici_dosya" > "$cikti_dosya"; then
            # Eslesme olmadiginda grep 1 dondurdugu icin bos cikti olusturulur
            : > "$cikti_dosya"
        fi
    else
        mv "$gecici_dosya" "$cikti_dosya"
        gecici_dosya=""
    fi

    [ -n "$gecici_dosya" ] && rm -f "$gecici_dosya"
    gunluk_yaz "BILGI" "Log suzme tamamlandi. Kaynak: $kaynak, Bas: ${baslangic:-yok}, Bit: ${bitis:-yok}, Kelime: ${anahtar:-yok}"
}

basarisiz_giris_sayisi() {
    local dosya="$1"
    local adet
    adet="$(grep -icE "$BASARISIZ_DESEN" "$dosya" 2>/dev/null || true)"
    echo "${adet:-0}"
}

en_cok_deneyen_ipler() {
    local dosya="$1"
    local sonuc
    local adet
    local ip

    sonuc="$(
        grep -iE "$BASARISIZ_DESEN" "$dosya" 2>/dev/null \
            | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' \
            | sort \
            | uniq -c \
            | sort -nr \
            | head -n "$LIMIT"
    )"

    if [ -z "$sonuc" ]; then
        echo "  Kayit bulunamadi"
        return 0
    fi

    while read -r adet ip; do
        echo "  $ip -> $adet deneme"
    done <<< "$sonuc"
}

# Hata satirlarinin basindaki tarih, host ve PID kisimlarini atip en cok tekrar edenleri bulur
en_sik_hatalar() {
    local dosya="$1"
    local sonuc
    local adet
    local mesaj

    sonuc="$(
        grep -iE '(error|fail|failed|critical|fatal|denied|unable|refused|cannot)' "$dosya" 2>/dev/null \
            | sed -E \
                -e 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]+ [^ ]+ //' \
                -e 's/^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} //' \
                -e 's/^[A-Z][a-z]{2} +[0-9]+ [0-9:]{8} [^ ]+ //' \
                -e 's/\[[0-9]+\]/[PID]/g' \
                -e 's/[[:space:]]+$//' \
            | sort \
            | uniq -c \
            | sort -nr \
            | head -n "$LIMIT"
    )"

    if [ -z "$sonuc" ]; then
        echo "  Hata mesaji bulunamadi"
        return 0
    fi

    while read -r adet mesaj; do
        echo "  [$adet kez] $mesaj"
    done <<< "$sonuc"
}

analiz_ozeti_yazdir() {
    local kaynak="$1"
    local suzulmus_dosya="$2"
    local baslangic="$3"
    local bitis="$4"
    local anahtar="$5"
    local toplam_satir
    local basarisiz_adet

    toplam_satir="$(wc -l < "$suzulmus_dosya" | tr -d ' ')"
    basarisiz_adet="$(basarisiz_giris_sayisi "$suzulmus_dosya")"

    echo "--- Log Analiz Raporu ---"
    echo "Dosya            : $kaynak"
    echo "Tarih Filtresi   : ${baslangic:-Tumu} - ${bitis:-Tumu}"
    echo "Kelime Filtresi  : ${anahtar:-Yok}"
    echo "Toplam Satir     : $toplam_satir"
    echo "Basarisiz Giris  : $basarisiz_adet"
    echo ""
    echo "En Cok Deneme Yapan IPler (Ilk $LIMIT):"
    en_cok_deneyen_ipler "$suzulmus_dosya"
    echo ""
    echo "En Sik Gorulen Hatalar (Ilk $LIMIT):"
    en_sik_hatalar "$suzulmus_dosya"
    echo "-------------------------"

    gunluk_yaz "BILGI" "Analiz tamamlandi. Satir: $toplam_satir, Basarisiz giris: $basarisiz_adet"
}

rapor_dosyasi_olustur() {
    local kaynak="$1"
    local suzulmus_dosya="$2"
    local baslangic="$3"
    local bitis="$4"
    local anahtar="$5"
    local zaman_damgasi
    local rapor_yolu

    if ! mkdir -p "$RAPOR_DIZINI" 2>> "$GUNLUK_DOSYASI"; then
        echo "Hata: Rapor klasoru olusturulamadi -> $RAPOR_DIZINI" >&2
        return 1
    fi

    zaman_damgasi="$(date '+%Y%m%d_%H%M%S')"
    rapor_yolu="$RAPOR_DIZINI/rapor_${zaman_damgasi}.txt"

    if ! analiz_ozeti_yazdir "$kaynak" "$suzulmus_dosya" "$baslangic" "$bitis" "$anahtar" > "$rapor_yolu" 2>> "$GUNLUK_DOSYASI"; then
        echo "Hata: Rapor dosyasina yazilamadi -> $rapor_yolu" >&2
        gunluk_yaz "HATA" "Rapor yazilamadi: $rapor_yolu"
        return 1
    fi

    gunluk_yaz "BILGI" "Rapor olusturuldu: $rapor_yolu"
    echo "$rapor_yolu"
}

cron_durumu() {
    local mevcut_cron
    if ! command -v crontab >/dev/null 2>&1; then
        echo "Hata: crontab komutu bulunamadi." >&2
        return 1
    fi

    mevcut_cron="$(crontab -l 2>/dev/null || true)"
    if printf '%s\n' "$mevcut_cron" | grep -qF -- "$CRON_ETIKETI"; then
        echo "Cron gorevi aktif:"
        printf '%s\n' "$mevcut_cron" | grep -F -- "$CRON_ETIKETI"
        return 0
    else
        echo "Aktif bir cron gorevi bulunamadi."
        return 1
    fi
}

cron_ekle() {
    local zaman="${1:-$VARSAYILAN_CRON}"
    local -a parcalar=()
    local mevcut_cron
    local temiz_cron
    local yeni_satir

    if ! command -v crontab >/dev/null 2>&1; then
        echo "Hata: crontab komutu bulunamadi." >&2
        gunluk_yaz "HATA" "crontab komutu eksik"
        return 1
    fi

    # 5 alanli cron zaman ifadesini kontrol eder
    read -r -a parcalar <<< "$zaman"
    if [ "${#parcalar[@]}" -ne 5 ]; then
        echo "Hata: Gecersiz cron zamani -> $zaman (Ornek: 0 * * * *)" >&2
        gunluk_yaz "HATA" "Gecersiz cron zamani: $zaman"
        return 1
    fi

    mevcut_cron="$(crontab -l 2>/dev/null || true)"
    temiz_cron="$(printf '%s\n' "$mevcut_cron" | grep -vF -- "$CRON_ETIKETI" || true)"
    yeni_satir="$zaman $BETIK_YOLU --rapor >/dev/null 2>&1 $CRON_ETIKETI"

    if [ -n "$temiz_cron" ]; then
        printf '%s\n%s\n' "$temiz_cron" "$yeni_satir" | crontab - 2>> "$GUNLUK_DOSYASI" || return 1
    else
        printf '%s\n' "$yeni_satir" | crontab - 2>> "$GUNLUK_DOSYASI" || return 1
    fi

    gunluk_yaz "BILGI" "Cron gorevi eklendi: $zaman"
    echo "Cron gorevi eklendi ($zaman)."
}

cron_kaldir() {
    local mevcut_cron
    local kalan_cron

    if ! command -v crontab >/dev/null 2>&1; then
        echo "Hata: crontab komutu bulunamadi." >&2
        gunluk_yaz "HATA" "crontab komutu eksik"
        return 1
    fi

    mevcut_cron="$(crontab -l 2>/dev/null || true)"
    if ! printf '%s\n' "$mevcut_cron" | grep -qF -- "$CRON_ETIKETI"; then
        echo "Kaldirilacak cron gorevi bulunamadi."
        return 0
    fi

    kalan_cron="$(printf '%s\n' "$mevcut_cron" | grep -vF -- "$CRON_ETIKETI" || true)"
    if [ -z "$kalan_cron" ]; then
        crontab -r 2>> "$GUNLUK_DOSYASI" || true
    else
        printf '%s\n' "$kalan_cron" | crontab - 2>> "$GUNLUK_DOSYASI" || return 1
    fi

    gunluk_yaz "BILGI" "Cron gorevi kaldirildi."
    echo "Cron gorevi kaldirildi."
}

# Arayuzler eklenene kadar varsayilan log uzerinde temel calistirma
if ! bagimlilik_kontrol || ! ortam_kontrol "$LOG_DOSYASI"; then
    exit 1
fi

SUZULMUS_TEST="$(mktemp)"
trap 'rm -f "$SUZULMUS_TEST"' EXIT

if log_suz "$LOG_DOSYASI" "" "" "" "$SUZULMUS_TEST"; then
    OLUSAN_RAPOR="$(rapor_dosyasi_olustur "$LOG_DOSYASI" "$SUZULMUS_TEST" "" "" "")"
    echo "Rapor kaydedildi: $OLUSAN_RAPOR"
    cat "$OLUSAN_RAPOR"
fi

cron_ekle
cron_durumu || true
cron_kaldir
cron_durumu || true
