# ESP32-DATV Bake-Tools

Skripte und eine Bedienoberfläche für die Stand-alone-DVB-S2-Bake auf dem ESP32-C3
(Firmware [ok1cdj/ESP32-DATV-SA](https://github.com/ok1cdj/ESP32-DATV-SA)).

Die Firmware sendet einen im Flash gespeicherten DVB-S2-Loop. Diese Werkzeuge bauen solche Loops aus Videos,
Testbildern oder einem Ordner mit Bildern, schreiben sie in den ESP32 und schalten die Bake ein und aus.
Die Firmware selbst wird nicht verändert; ein fertiges Firmware-Abbild lässt sich aber mit Sicherung einspielen.

![Bedienoberfläche](bilder/bake_gui.png)

- Loop bauen und schreiben: `bake_neu.sh`, `bake_video.sh`, `bake_schreiben.sh`
- Bake steuern: `bake.sh an | aus | status | freq MHz | pegel AMP | ...`
- alle Textbefehle der Firmware: `cmd_esp32_DATV.sh`
- Bedienoberfläche mit QO-100-Raster, Frequenzablage je ESP32 (MAC) und USB-Autostart als systemd-Benutzerdienst: `bake_gui.py`
- Firmware-Abbild schreiben mit Prüfung, Flash-Sicherung und Rückfrage, Einstellungen und Loop bleiben: `bake_firmware.sh` (`bake.sh firmware`)
- Fernsteuerung der laufenden Oberfläche über eine HTTP-API (nur eigenes Netz) mit dem Befehlsskript `bake_api.sh`

**Die ganze Dokumentation steht in [doku.html](doku.html)** (nach dem Klonen im Browser öffnen, in der Oberfläche
unter Hilfe → Dokumentation).

## Kurz

```bash
cp station.conf.beispiel station.conf     # Rufzeichen, Locator usw. eintragen
./bake_video.sh                           # Testbild mit den Stationsdaten
./bake_neu.sh -v media/bake_N0CALL.mp4 -s 0 -f 2345 -a 13
./bake_gui.py
```

Voraussetzungen: Linux, Python 3 mit pyserial, Pillow und tkinter, ffmpeg, esptool und die Werkzeuge aus
[ok1cdj/ESP32-ATV](https://github.com/ok1cdj/ESP32-ATV) in `~/sdr/ESP32-ATV` (oder `ATV_DIR`).

Der Betrieb der Bake braucht eine Amateurfunkzulassung.

Lizenz: MIT, siehe [LICENSE](LICENSE). Firmware und ESP32-ATV von ok1cdj stehen unter ihren eigenen Lizenzen.
