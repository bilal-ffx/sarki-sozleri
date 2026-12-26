# Şarkı Sözleri

Spotify'da çalan şarkının sözlerini ekranın köşesinde, bütün pencerelerin üstünde gösteren küçük bir macOS uygulaması. Sözler şarkıyla birlikte kayar, söylenen kelime renkle vurgulanır.

## Özellikler

- Dört köşeden birine sabitlenen, hep üstte duran söz kartı
- Kelime kelime vurgulama. Kelime zamanı olmayan şarkılarda satır süresinden tahmin edilir.
- Ayarlanabilir yazı boyutu, kart genişliği, arka plan opaklığı, satır sayısı ve vurgu rengi
- Her yerden çalışan, değiştirilebilir klavye kısayolları
- Sözler kaydığında 0,5 saniyelik adımlarla zamanlama ayarı
- Menü çubuğundan kontrol, girişte otomatik başlatma

## Gereksinimler

- macOS 13 veya üstü
- Spotify masaüstü uygulaması
- Xcode Komut Satırı Araçları: `xcode-select --install`

## Kurulum

```bash
git clone https://github.com/bilal-ffx/sarki-sozleri.git
cd sarki-sozleri
bash build.sh
```

Betik uygulamayı derler, `~/Applications` klasörüne kurar ve açar. Terminal kullanmadan kurmak için `Derle.command` dosyasına çift tıklayabilirsin.

İlk açılışta macOS, Spotify'a erişim izni ister. İzni kaçırırsan: Sistem Ayarları → Gizlilik ve Güvenlik → Otomasyon → SarkiSozleri → Spotify.

## Varsayılan kısayollar

| Kısayol | İşlev |
| --- | --- |
| ⌃⌥L | Sözleri göster / gizle |
| ⌃⌥= / ⌃⌥- | Yazıyı büyüt / küçült |
| ⌃⌥↑ / ⌃⌥↓ | Arka planı koyulaştır / şeffaflaştır |
| ⌃⌥→ / ⌃⌥← | Sözleri öne / geri al (0,5 sn) |
| ⌃⌥K | Köşe değiştir |
| ⌃⌥W | Kelime vurgusunu aç / kapat |
| ⌃⌥R | Sözleri yeniden ara |
| ⌃⌥, | Ayarları aç |

`=`, `-` ve `,` kısayolları tuşun fiziksel yerine bağlıdır, Türkçe klavyede farklı karaktere denk gelebilir. Ayarlar penceresi doğru tuşu gösterir.

## Gizlilik

Sözleri bulmak için şarkı adı, sanatçı, albüm ve süre [LRCLIB](https://lrclib.net) servisine gönderilir. Hesap veya API anahtarı gerekmez. Çalan şarkılar yalnızca bilgisayarındaki `~/Library/Logs/SarkiSozleri.log` dosyasına kaydedilir.

## Not

Spotify ile resmî bir bağlantısı yoktur. Sözler LRCLIB'den gelir, bu depoda şarkı sözü bulunmaz.

## Lisans

[MIT](LICENSE)

---

Bilal Garanlı · [bilalgaranli.com](https://bilalgaranli.com)
