#!/usr/bin/env bash

# Betik farkli bir dizinden calistirilsa bile proje kokunu dogru bulmak icin yol hesabi
BETIK_DIZINI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJE_DIZINI="$(cd "$BETIK_DIZINI/.." && pwd)"
AYAR_DOSYASI="$PROJE_DIZINI/config/analyzer.conf"

# Varsa ayar dosyasindaki degiskenleri mevcut kabuk ortamina yukle
if [ -f "$AYAR_DOSYASI" ]; then
    # shellcheck source=/dev/null
    source "$AYAR_DOSYASI"
fi

# Ilk asama kontrolu icin baslangic bilgilerini ekrana yazdir
echo "Log analiz araci baslatildi."
echo "Secili log dosyasi: ${VARSAYILAN_LOG:-/var/log/syslog}"
