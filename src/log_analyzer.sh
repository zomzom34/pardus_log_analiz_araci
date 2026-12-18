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
SON_RAPOR_YOLU=""

# TUI icindeki secili dosya ve filtre durumunu tutar
TUI_LOG="$LOG_DOSYASI"
TUI_BASLANGIC=""
TUI_BITIS=""
TUI_ANAHTAR=""

# GUI icindeki secili dosya ve filtre durumunu tutar
GUI_LOG="$LOG_DOSYASI"
GUI_BASLANGIC=""
GUI_BITIS=""
GUI_ANAHTAR=""
GUI_KAYDET="FALSE"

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
    for arac in awk grep sort uniq head date mkdir find mktemp sed wc tr du stat cut; do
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
        if ! grep -iF -- "$anahtar" "$gecici_dosya" > "$cikti_dosyasi"; then
            # Eslesme olmadiginda grep 1 dondurdugu icin bos cikti olusturulur
            : > "$cikti_dosya"
        fi
    else
        mv "$gecici_dosya" "$cikti_dosyasi"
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

# Basarisiz giris satirlarindan hedef alinan kullanici adlarini ayiklar
en_cok_hedeflenen_kullanicilar() {
    local dosya="$1"
    local sonuc
    local adet
    local kullanici

    sonuc="$(
        grep -iE "$BASARISIZ_DESEN" "$dosya" 2>/dev/null \
            | sed -nE \
                -e 's/.*Failed password for invalid user ([^ ]+) from .*/\1/p' \
                -e 's/.*Failed password for ([^ ]+) from .*/\1/p' \
                -e 's/.*Invalid user ([^ ]+) from .*/\1/p' \
                -e 's/.*user=([^ ]+).*/\1/p' \
            | sort \
            | uniq -c \
            | sort -nr \
            | head -n "$LIMIT"
    )"

    if [ -z "$sonuc" ]; then
        echo "  Kullanici kaydi bulunamadi"
        return 0
    fi

    while read -r adet kullanici; do
        echo "  $kullanici -> $adet deneme"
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
    local dosya_boyutu
    local son_guncelleme

    toplam_satir="$(wc -l < "$suzulmus_dosya" | tr -d ' ')"
    basarisiz_adet="$(basarisiz_giris_sayisi "$suzulmus_dosya")"
    dosya_boyutu="$(du -h "$kaynak" 2>/dev/null | cut -f1)"
    son_guncelleme="$(stat -c '%y' "$kaynak" 2>/dev/null | cut -d'.' -f1)"

    echo "--- Log Analiz Raporu ---"
    echo "Dosya            : $kaynak"
    echo "Dosya Boyutu     : ${dosya_boyutu:-Bilinmiyor}"
    echo "Son Guncelleme   : ${son_guncelleme:-Bilinmiyor}"
    echo "Tarih Filtresi   : ${baslangic:-Tumu} - ${bitis:-Tumu}"
    echo "Kelime Filtresi  : ${anahtar:-Yok}"
    echo "Toplam Satir     : $toplam_satir"
    echo "Basarisiz Giris  : $basarisiz_adet"
    echo ""
    echo "En Cok Deneme Yapan IPler (Ilk $LIMIT):"
    en_cok_deneyen_ipler "$suzulmus_dosya"
    echo ""
    echo "En Cok Hedef Alinan Kullanicilar (Ilk $LIMIT):"
    en_cok_hedeflenen_kullanicilar "$suzulmus_dosya"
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

# CLI, TUI ve GUI tarafindan ortak kullanilan analiz akisi
analiz_akisi_calistir() {
    local hedef_log="$1"
    local baslangic="$2"
    local bitis="$3"
    local anahtar="$4"
    local rapor_kaydet="$5"
    local suzulen

    SON_RAPOR_YOLU=""
    ortam_kontrol "$hedef_log" || return 1

    suzulen="$(mktemp)" || return 1
    if ! log_suz "$hedef_log" "$baslangic" "$bitis" "$anahtar" "$suzulen"; then
        rm -f "$suzulen"
        return 1
    fi

    if [ "$rapor_kaydet" -eq 1 ]; then
        SON_RAPOR_YOLU="$(rapor_dosyasi_olustur "$hedef_log" "$suzulen" "$baslangic" "$bitis" "$anahtar")" || {
            rm -f "$suzulen"
            return 1
        }
        cat "$SON_RAPOR_YOLU"
        echo "Rapor kaydedildi: $SON_RAPOR_YOLU"
    else
        analiz_ozeti_yazdir "$hedef_log" "$suzulen" "$baslangic" "$bitis" "$anahtar"
    fi

    rm -f "$suzulen"
}

kullanim_goster() {
    echo "Kullanim: $0 [SECENEKLER]"
    echo ""
    echo "Calisma Kipleri:"
    echo "  --cli                       Komut satiri kipinde calistirir (varsayilan)"
    echo "  --tui                       Terminal arayuzunu (whiptail) acar"
    echo "  --gui                       Grafik arayuzu (yad) acar"
    echo ""
    echo "Analiz Secenekleri:"
    echo "  -l, --log <dosya>           Analiz edilecek log dosyasi"
    echo "  -b, --baslangic <YYYY-AA-GG> Baslangic tarihi filtresi"
    echo "  -s, --bitis <YYYY-AA-GG>    Bitis tarihi filtresi"
    echo "  -k, --kelime <ifade>        Anahtar kelime filtresi"
    echo "  -r, --rapor                 Ozeti reports klasorune dosya olarak kaydeder"
    echo "      --liste                 Okunabilir log dosyalarini listeler"
    echo ""
    echo "Zamanlama ve Yardim:"
    echo "      --cron-ekle [zaman]     Otomatik rapor gorevini crontab'a ekler"
    echo "      --cron-kaldir           Kayitli cron gorevini kaldirir"
    echo "      --cron-durum            Aktif cron gorevini gosterir"
    echo "  -h, --yardim                Bu yardim metnini gosterir"
}

tui_log_sec() {
    local -a secenekler=("0" "Elle dosya yolu gir")
    local secim
    local girilen
    local i

    log_dosyalarini_tara "$KAYNAK_KLASOR" >/dev/null 2>&1 || true
    for ((i = 0; i < ${#BULUNAN_LOGLAR[@]}; i++)); do
        secenekler+=("$((i + 1))" "${BULUNAN_LOGLAR[$i]}")
    done

    # whiptail secimi stderr'e yazdigi icin yonlendirme yapilir
    if ! secim="$(whiptail --title "Log Secimi" --menu "Analiz edilecek log dosyasini secin:" 20 76 10 "${secenekler[@]}" 3>&1 1>&2 2>&3)"; then
        return 0
    fi

    if [ "$secim" = "0" ]; then
        if ! girilen="$(whiptail --title "Dosya Yolu" --inputbox "Log dosya yolunu yazin:" 10 68 "$TUI_LOG" 3>&1 1>&2 2>&3)"; then
            return 0
        fi
    else
        girilen="${BULUNAN_LOGLAR[$((secim - 1))]}"
    fi

    if [ ! -r "$girilen" ]; then
        whiptail --title "Hata" --msgbox "Dosya bulunamadi veya okuma izni yok:\n$girilen" 10 68
        return 0
    fi

    TUI_LOG="$girilen"
}

tui_tarih_ayarla() {
    local yeni_bas
    local yeni_bit

    if ! yeni_bas="$(whiptail --title "Baslangic Tarihi" --inputbox "Baslangic tarihi (YYYY-AA-GG, bos = tumu):" 10 65 "$TUI_BASLANGIC" 3>&1 1>&2 2>&3)"; then
        return 0
    fi
    if [ -n "$yeni_bas" ] && ! tarih_gecerli_mi "$yeni_bas"; then
        whiptail --title "Hata" --msgbox "Gecersiz tarih bicimi: $yeni_bas\nBeklenen: YYYY-AA-GG" 10 60
        return 0
    fi

    if ! yeni_bit="$(whiptail --title "Bitis Tarihi" --inputbox "Bitis tarihi (YYYY-AA-GG, bos = tumu):" 10 65 "$TUI_BITIS" 3>&1 1>&2 2>&3)"; then
        return 0
    fi
    if [ -n "$yeni_bit" ] && ! tarih_gecerli_mi "$yeni_bit"; then
        whiptail --title "Hata" --msgbox "Gecersiz tarih bicimi: $yeni_bit\nBeklenen: YYYY-AA-GG" 10 60
        return 0
    fi

    if [ -n "$yeni_bas" ] && [ -n "$yeni_bit" ] && [[ "$yeni_bas" > "$yeni_bit" ]]; then
        whiptail --title "Hata" --msgbox "Baslangic tarihi bitis tarihinden buyuk olamaz." 10 60
        return 0
    fi

    TUI_BASLANGIC="$yeni_bas"
    TUI_BITIS="$yeni_bit"
}

tui_cron_yonet() {
    local secim
    local zaman
    local sonuc

    while true; do
        if ! secim="$(whiptail --title "Cron Zamanlama" --menu "Yapmak istediginiz islemi secin:" 15 65 4 \
            "1" "Cron gorevi ekle ($VARSAYILAN_CRON)" \
            "2" "Kayitli cron gorevini kaldir" \
            "3" "Cron durumunu goster" \
            "4" "Ana menuye don" 3>&1 1>&2 2>&3)"; then
            break
        fi

        case "$secim" in
            1)
                if zaman="$(whiptail --title "Cron Zamani" --inputbox "5 alanli cron zamani girin:" 10 60 "$VARSAYILAN_CRON" 3>&1 1>&2 2>&3)"; then
                    sonuc="$(cron_ekle "$zaman" 2>&1)"
                    whiptail --title "Cron Bilgisi" --msgbox "$sonuc" 10 65
                fi
                ;;
            2)
                sonuc="$(cron_kaldir 2>&1)"
                whiptail --title "Cron Bilgisi" --msgbox "$sonuc" 10 65
                ;;
            3)
                sonuc="$(cron_durumu 2>&1 || true)"
                whiptail --title "Cron Durumu" --msgbox "$sonuc" 12 75
                ;;
            4)
                break
                ;;
        esac
    done
}

tui_baslat() {
    local secim
    local yeni_kelime
    local gecici_cikti
    local ozet_bilgi

    if ! command -v whiptail >/dev/null 2>&1; then
        echo "Hata: whiptail kurulu degil. Kurulum: sudo apt install whiptail" >&2
        gunluk_yaz "HATA" "TUI baslatilamadi: whiptail yok"
        return 1
    fi

    while true; do
        ozet_bilgi="Dosya: $TUI_LOG\nTarih: ${TUI_BASLANGIC:-Tumu} - ${TUI_BITIS:-Tumu} | Kelime: ${TUI_ANAHTAR:-Yok}"

        if ! secim="$(whiptail --title "Pardus Log Analiz Araci (TUI)" --menu "$ozet_bilgi" 21 76 7 \
            "1" "Log dosyasi sec" \
            "2" "Tarih araligi gir" \
            "3" "Anahtar kelime gir" \
            "4" "Analizi calistir" \
            "5" "Analiz yap ve rapor kaydet" \
            "6" "Cron zamanlama islemleri" \
            "7" "Cikis" 3>&1 1>&2 2>&3)"; then
            break
        fi

        case "$secim" in
            1)
                tui_log_sec
                ;;
            2)
                tui_tarih_ayarla
                ;;
            3)
                if yeni_kelime="$(whiptail --title "Anahtar Kelime" --inputbox "Suzulecek kelime (bos = filtre yok):" 10 65 "$TUI_ANAHTAR" 3>&1 1>&2 2>&3)"; then
                    TUI_ANAHTAR="$yeni_kelime"
                fi
                ;;
            4)
                gecici_cikti="$(mktemp)" || continue
                if analiz_akisi_calistir "$TUI_LOG" "$TUI_BASLANGIC" "$TUI_BITIS" "$TUI_ANAHTAR" 0 > "$gecici_cikti" 2>&1; then
                    whiptail --title "Analiz Sonucu" --scrolltext --textbox "$gecici_cikti" 22 76
                else
                    whiptail --title "Hata" --msgbox "$(cat "$gecici_cikti")" 12 70
                fi
                rm -f "$gecici_cikti"
                ;;
            5)
                gecici_cikti="$(mktemp)" || continue
                if analiz_akisi_calistir "$TUI_LOG" "$TUI_BASLANGIC" "$TUI_BITIS" "$TUI_ANAHTAR" 1 > "$gecici_cikti" 2>&1; then
                    whiptail --title "Kaydedilen Rapor" --scrolltext --textbox "$SON_RAPOR_YOLU" 22 76
                else
                    whiptail --title "Hata" --msgbox "$(cat "$gecici_cikti")" 12 70
                fi
                rm -f "$gecici_cikti"
                ;;
            6)
                tui_cron_yonet
                ;;
            7)
                break
                ;;
        esac
    done
}

gui_cron_yonet() {
    local cikti
    local ret
    local zaman
    local sonuc

    while true; do
        # Cift cikis kodlari form degerini dondurur, tek kodlar pencereyi kapatir
        cikti="$(yad --form --center --width=460 \
            --title="Cron Zamanlama Yonetimi" \
            --text="Otomatik rapor gorevini buradan yonetebilirsiniz:" \
            --separator="|" \
            --field="Cron Zamani (5 alan)" "$VARSAYILAN_CRON" \
            --button="Gorevi Ekle:0" \
            --button="Gorevi Kaldir:2" \
            --button="Durumu Gor:4" \
            --button="Geri Don:1" 2>/dev/null)"
        ret=$?

        IFS='|' read -r zaman _ <<< "$cikti"

        case "$ret" in
            0)
                if sonuc="$(cron_ekle "$zaman" 2>&1)"; then
                    yad --info --no-markup --center --width=420 --title="Cron Bilgisi" --text="$sonuc" --button="Tamam:0" 2>/dev/null
                else
                    yad --error --no-markup --center --width=420 --title="Hata" --text="$sonuc" --button="Tamam:0" 2>/dev/null
                fi
                ;;
            2)
                if sonuc="$(cron_kaldir 2>&1)"; then
                    yad --info --no-markup --center --width=420 --title="Cron Bilgisi" --text="$sonuc" --button="Tamam:0" 2>/dev/null
                else
                    yad --error --no-markup --center --width=420 --title="Hata" --text="$sonuc" --button="Tamam:0" 2>/dev/null
                fi
                ;;
            4)
                sonuc="$(cron_durumu 2>&1 || true)"
                yad --info --no-markup --center --width=540 --title="Cron Durumu" --text="$sonuc" --button="Tamam:0" 2>/dev/null
                ;;
            *)
                break
                ;;
        esac
    done
}

gui_baslat() {
    local cikti
    local ret
    local yeni_log
    local yeni_bas
    local yeni_bit
    local yeni_anahtar
    local yeni_kaydet
    local rapor_bayrak
    local gecici_cikti
    local hedef_gosterim

    if ! command -v yad >/dev/null 2>&1; then
        echo "Hata: yad kurulu degil. Kurulum: sudo apt install yad" >&2
        gunluk_yaz "HATA" "GUI baslatilamadi: yad yok"
        return 1
    fi

    if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
        echo "Hata: Grafik ekran ortami bulunamadi (DISPLAY/WAYLAND_DISPLAY yok)." >&2
        gunluk_yaz "HATA" "GUI baslatilamadi: grafik ortam yok"
        return 1
    fi

    while true; do
        cikti="$(yad --form --center --width=560 \
            --title="Pardus Log Analiz Araci" \
            --text="Analiz seceneklerini belirleyip asagidan islem secin:" \
            --date-format="%Y-%m-%d" \
            --separator="|" \
            --field="Log Dosyasi:FL" "$GUI_LOG" \
            --field="Baslangic Tarihi (YYYY-AA-GG):DT" "$GUI_BASLANGIC" \
            --field="Bitis Tarihi (YYYY-AA-GG):DT" "$GUI_BITIS" \
            --field="Anahtar Kelime" "$GUI_ANAHTAR" \
            --field="Raporu dosyaya kaydet:CHK" "$GUI_KAYDET" \
            --button="Analiz Et:0" \
            --button="Cron Yonetimi:2" \
            --button="Cikis:1" 2>/dev/null)"
        ret=$?

        if [ "$ret" -eq 1 ] || [ "$ret" -eq 252 ]; then
            break
        fi

        IFS='|' read -r yeni_log yeni_bas yeni_bit yeni_anahtar yeni_kaydet _ <<< "$cikti"
        GUI_LOG="$yeni_log"
        GUI_BASLANGIC="$yeni_bas"
        GUI_BITIS="$yeni_bit"
        GUI_ANAHTAR="$yeni_anahtar"
        GUI_KAYDET="$yeni_kaydet"

        if [ "$ret" -eq 2 ]; then
            gui_cron_yonet
            continue
        fi

        rapor_bayrak=0
        [ "$GUI_KAYDET" = "TRUE" ] && rapor_bayrak=1

        gecici_cikti="$(mktemp)" || continue
        if analiz_akisi_calistir "$GUI_LOG" "$GUI_BASLANGIC" "$GUI_BITIS" "$GUI_ANAHTAR" "$rapor_bayrak" > "$gecici_cikti" 2>&1; then
            if [ "$rapor_bayrak" -eq 1 ]; then
                hedef_gosterim="$SON_RAPOR_YOLU"
                yad --text-info --center --width=700 --height=520 \
                    --title="Kaydedilen Rapor ($SON_RAPOR_YOLU)" \
                    --fontname="Monospace 10" \
                    --button="Kapat:0" < "$hedef_gosterim" 2>/dev/null
            else
                yad --text-info --center --width=700 --height=520 \
                    --title="Analiz Sonucu" \
                    --fontname="Monospace 10" \
                    --button="Kapat:0" < "$gecici_cikti" 2>/dev/null
            fi
        else
            yad --error --no-markup --center --width=480 --title="Hata" --text="$(cat "$gecici_cikti")" --button="Tamam:0" 2>/dev/null
        fi
        rm -f "$gecici_cikti"
    done
}

# Komut satiri parametrelerini ayirir ve secilen kipi calistirir
main() {
    local kip="cli"
    local islem="analiz"
    local hedef_log="$LOG_DOSYASI"
    local baslangic=""
    local bitis=""
    local anahtar=""
    local rapor_kaydet=0
    local cron_zaman=""
    local log_oge

    bagimlilik_kontrol || return 1

    while [ $# -gt 0 ]; do
        case "$1" in
            --cli)
                kip="cli"
                shift
                ;;
            --tui)
                kip="tui"
                shift
                ;;
            --gui)
                kip="gui"
                shift
                ;;
            -l|--log)
                if [ $# -lt 2 ] || [ -z "$2" ]; then
                    echo "Hata: $1 parametresi icin dosya yolu girilmedi." >&2
                    return 1
                fi
                hedef_log="$2"
                shift 2
                ;;
            -b|--baslangic)
                if [ $# -lt 2 ] || [ -z "$2" ]; then
                    echo "Hata: $1 parametresi icin tarih girilmedi." >&2
                    return 1
                fi
                baslangic="$2"
                shift 2
                ;;
            -s|--bitis)
                if [ $# -lt 2 ] || [ -z "$2" ]; then
                    echo "Hata: $1 parametresi icin tarih girilmedi." >&2
                    return 1
                fi
                bitis="$2"
                shift 2
                ;;
            -k|--kelime)
                if [ $# -lt 2 ] || [ -z "$2" ]; then
                    echo "Hata: $1 parametresi icin anahtar kelime girilmedi." >&2
                    return 1
                fi
                anahtar="$2"
                shift 2
                ;;
            -r|--rapor)
                rapor_kaydet=1
                shift
                ;;
            --liste)
                islem="liste"
                shift
                ;;
            --cron-ekle)
                islem="cron_ekle"
                # --cron-ekle tek basina verilirse varsayilan zaman ayari kullanilir
                if [ $# -ge 2 ] && [[ "$2" != -* ]]; then
                    cron_zaman="$2"
                    shift 2
                else
                    shift
                fi
                ;;
            --cron-kaldir)
                islem="cron_kaldir"
                shift
                ;;
            --cron-durum)
                islem="cron_durum"
                shift
                ;;
            -h|--yardim)
                kullanim_goster
                return 0
                ;;
            *)
                echo "Hata: Bilinmeyen parametre -> $1" >&2
                kullanim_goster >&2
                return 1
                ;;
        esac
    done

    case "$kip" in
        tui)
            tui_baslat
            ;;
        gui)
            gui_baslat
            ;;
        cli)
            case "$islem" in
                liste)
                    log_dosyalarini_tara "$KAYNAK_KLASOR" || return 1
                    if [ "${#BULUNAN_LOGLAR[@]}" -eq 0 ]; then
                        echo "Okunabilir log dosyasi bulunamadi."
                    else
                        for log_oge in "${BULUNAN_LOGLAR[@]}"; do
                            echo "$log_oge"
                        done
                    fi
                    ;;
                cron_ekle)
                    cron_ekle "$cron_zaman"
                    ;;
                cron_kaldir)
                    cron_kaldir
                    ;;
                cron_durum)
                    cron_durumu
                    ;;
                analiz)
                    analiz_akisi_calistir "$hedef_log" "$baslangic" "$bitis" "$anahtar" "$rapor_kaydet"
                    ;;
            esac
            ;;
    esac
}

main "$@"
