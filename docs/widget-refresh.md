# Widget güncellemesi ve kilit ekranı

Widget, iOS bir zaman çizelgesi istediğinde kayıtlı istasyonun WAQI verisini kendisi sorgular. Uygulamanın açık olması gerekmez. İlk kullanımda uygulama açılmalı ve geçerli bir istasyon ölçümü alınmalıdır. Widget arka planda yeni GPS konumu belirlemez; kayıtlı koordinatı kullanır.

Kayıtlı istasyonun ölçümü yaklaşık 2 saatten eskiyse, aynı koordinatın geo akışı ve şehir akışı da sorulur. En yeni gerçek ölçüm zamanı gösterilir. Aynı yaşta birden fazla sonuç varsa kayıtlı istasyon kalır. Sayı uydurulmaz.

Yaklaşık 20 dakika sonrası için yenileme talebi verilir. Gerçek çalışma zamanını iOS; görünürlük, pil ve sistem bütçesine göre belirler. [Apple: Widget güncellemeleri](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date).

İstasyonun kaynak ölçüm saati korunur. `time.iso` ve `time.s` + `time.tz` gerçek andır. WAQI `time.v` alanı istasyon saatini UTC gibi taşıdığı için kullanılmaz; İstanbul için bu alan gerçek andan 3 saat ileridedir. Eski bir ölçümün AQI değeri gizlenmez ve “Veri eski” yazılmaz. Ölçüm zamanı yanında görünür. Hiç ölçüm yoksa “Veri yok” gösterilir. Ağ hatasında kayıtlı ölçüm ve saati olduğu gibi kalır.

## Kilit ekranına ekleme

1. Yeni uygulama sürümünü açıp hava kalitesi verisinin yüklenmesini bekleyin.
2. Kilit ekranına basılı tutun; **Özelleştir → Kilit Ekranı** yolunu izleyin.
3. Saatin altındaki **Widget Ekle** alanından **AeroGuard** seçin. Dairesel veya dikdörtgen görünümü ekleyin.
4. Tek satırlık görünüm için saatin üstündeki tarih alanına dokunup AeroGuard'ı seçin.
5. **Bitti** ile kaydedin.

Ana ekrandaki küçük ve orta boyutlar da desteklenmeye devam eder. Yerleşik Widget Rehberi bu adımları açıklar.

## Geliştirme kontrolü

```sh
npm --prefix aeroguard-mobile run test:data
```

Kontroller, kayıtlı ölçümün yaşından bağımsız olarak AQI sayısının göründüğünü, hiç kayıt yoksa “Veri yok” kaldığını ve 2 saatten eski istasyonda daha yeni geo/şehir ölçümünün seçildiğini sınar. Ağ hatası kayıtlı sayıyı silmez. Gerçek cihazdaki kilit ekranı yerleşimi ve iOS'un fiilî yenileme zamanlaması ayrıca doğrulanmalıdır.

Uygulama, açık olan sitede `airQualityData` köprüsü varsa onu kullanır. Yayınlanmış sitede bu köprü yoksa, konum isteğinden gelen ilk istasyon yanıtını aynı kayda yazar; arama ve yakın istasyon yanıtları widget kaydını değiştirmez. Yeni web sürümü yayınlandığında resmi köprü geçerlidir. Widget'ın kendi WAQI yenilemesi ancak bu kayıt yazıldıktan sonra çalışır.
