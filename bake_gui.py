#!/usr/bin/env python3
"""Kleine Bedienoberflaeche fuer die Stand-alone-Bake auf dem ESP32-C3.

    ./bake_gui.py

Zeigt, ob der C3 eingesteckt ist und ob die Bake sendet, schaltet sie ein und aus, baut einen neuen Loop aus einem
Verzeichnis mit Bildern/Videos und schreibt fertige Loops per Doppelklick in den C3. Die Oberflaeche ruft nur die
vorhandenen Skripte auf (bake_an.sh, bake_aus.sh, bake_status.sh, bake_video.sh, bake_neu.sh, bake_schreiben.sh).
Alle Eingaben (Verzeichnis, Sekunden je Bild, Frequenz, Pegel, Symbolrate ...) stehen in gui.conf und sind beim
naechsten Start wieder da.

Das QO-100-Raster oben setzt die Sendefrequenz per Klick auf einen Kanal des Breitband-Transponders (BATC-Bandplan).
"Sendefrequenz" ist die Frequenz, auf der das Signal wirklich liegen soll; in den Loop kommt Sendefrequenz minus Ablage.
Die Ablage ist bei jedem ESP32 anders und wird je MAC gemerkt (Auswahlliste am Feld "Ablage kHz"); beim Einstecken
gilt der Wert des erkannten ESP32. Beispiel: ein Loop mit 2344,826 MHz wird auf 2345,000 MHz empfangen, Ablage +174 kHz.

Menue "Dienst": richtet einen systemd-Benutzerdienst ein (esp32-datv-bake-gui.service, ohne sudo), der diese Oberflaeche
startet, sobald der gerade eingesteckte ESP32 wieder eingesteckt wird. Der Dienst haengt an der Geraete-Einheit des
seriellen Ports (/dev/serial/by-id/..., enthaelt die MAC) und gilt nur fuer die dort eingetragenen ESP32.
Die Oberflaeche laeuft nur einmal; ein zweiter Start holt das vorhandene Fenster nach vorn.

Fern-API: solange das Fenster laeuft, nimmt es Befehle per HTTP an (Port 8120, "api_port" in gui.conf, 0 = aus), nur
aus dem eigenen Netz (private Adressen und localhost). Beispiel: curl http://RECHNER:8120/status, /an, /aus,
/kanal/N2, /schreiben/loops/....bin; alle Befehle: curl http://RECHNER:8120/hilfe oder ./bake_api.sh hilfe.
"""
import fcntl
import glob
import ipaddress
import json
import os
import queue
import re
import signal
import struct
import subprocess
import sys
import threading
import time
import tkinter as tk
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from tkinter import filedialog, messagebox, ttk

HIER = os.path.dirname(os.path.abspath(__file__))
CONF = os.path.join(HIER, "gui.conf")
STATION = os.path.join(HIER, "station.conf")
GITHUB = "https://github.com/dg7ndv/ESP32-DATV-Bake-Tools"
MUSTER = "/dev/serial/by-id/usb-Espressif_USB_JTAG_serial_debug_unit_*-if00"   # der Stern ist die MAC
DIENST = "esp32-datv-bake-gui.service"                        # systemd-Benutzerdienst: Start beim Einstecken
EINHEIT = os.path.join(os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config")), "systemd", "user", DIENST)
SYMBOLE = 12_300_000                                          # so viele Symbole fasst die Flash-Partition
RATEN = [333333, 250000, 125000, 100000, 50000, 40000]
QO_DL = 8089.5                                                # MHz: Downlink = Uplink + 8089,5
STANDARD = {"verz": "", "sek": "20", "kennung": True, "freq": "2345.000", "ablage": "0", "amp": "480", "baud": "333333",
            "fec": "3/4", "zuletzt": "", "verlauf": [], "unten_an": True, "ablagen": {},   # ablagen: MAC -> kHz
            "api_port": 8120}                                 # Fern-API (HTTP), 0 = aus
# QO-100 Breitband-Transponder, Uplink (BATC-Bandplan): (Name, Mitte MHz, Breite MHz, Zeile, Symbolraten)
KANAELE = ([(f"W{n + 1}", 2403.75 + 1.5 * n, 1.30, 0, "1 MS/s (im Loop hoechstens 333 kS/s)") for n in range(3)]
           + [(f"N{n + 1}", 2403.25 + 0.5 * n, 0.42, 1, "250-500 kS/s") for n in range(14)]
           + [(str(n + 1), 2403.25 + 0.25 * n, 0.20, 2, "33-125 kS/s") for n in range(27)])


def lade_conf():
    conf = dict(STANDARD)
    try:
        with open(CONF) as f:
            conf.update(json.load(f))
    except (OSError, ValueError):
        pass
    if not conf["zuletzt"]:                                   # von bake_neu.sh gemerkt: der Loop, der im C3 liegt
        try:
            with open(os.path.join(HIER, "loops", "aktuell.conf")) as f:
                conf["zuletzt"] = dict(z.strip().split("=", 1) for z in f if "=" in z).get("LOOP", "")
        except OSError:
            pass
    return conf


def systemctl(*args):
    r = subprocess.run(["systemctl", "--user", *args], capture_output=True, text=True)
    return r.returncode, (r.stdout + r.stderr).strip()


def dienst_geraete():
    """Die ESP32, fuer die der Autostart-Dienst eingerichtet ist: {MAC: Port unter /dev/serial/by-id}."""
    try:
        with open(EINHEIT) as f:
            return dict(re.findall(r"^# Geraet: (\S+) (\S+)$", f.read(), re.M))
    except OSError:
        return {}


def dienst_schreibe(geraete):
    """Dienst fuer diese ESP32 einrichten; ohne Geraete wird er entfernt. Liefert die Meldungen von systemctl."""
    meldung = [systemctl("disable", DIENST)[1]] if os.path.exists(EINHEIT) else []
    if not geraete:
        if os.path.exists(EINHEIT):
            os.remove(EINHEIT)
        meldung.append(systemctl("daemon-reload")[1])
        return "\n".join(m for m in meldung if m)
    einheiten = [subprocess.run(["systemd-escape", "--path", "--suffix=device", port], capture_output=True,
                                text=True).stdout.strip() for port in geraete.values()]
    os.makedirs(os.path.dirname(EINHEIT), exist_ok=True)
    with open(EINHEIT, "w") as f:
        f.write("# Von bake_gui.py geschrieben (Menue Dienst). Startet die Bedienoberflaeche, sobald einer dieser\n"
                "# ESP32 eingesteckt wird. Entfernen: Menue Dienst oder systemctl --user disable " + DIENST + "\n"
                + "".join(f"# Geraet: {mac} {port}\n" for mac, port in geraete.items())
                + "[Unit]\nDescription=ESP32 DATV-Bake: Bedienoberflaeche beim Einstecken starten\n\n"
                f"[Service]\nExecStart={os.path.abspath(__file__)}\n\n"
                "[Install]\n" + "".join(f"WantedBy={e}\n" for e in einheiten))
    meldung.append(systemctl("daemon-reload")[1])
    meldung.append(systemctl("enable", DIENST)[1])        # Geraete-Einheiten entstehen erst beim Einstecken:
    return "\n".join(z for m in meldung for z in m.splitlines() if z and "non-existent unit" not in z)


def finde_geraet():
    """(Port, MAC) des eingesteckten ESP32; (None, None), wenn keiner steckt. C3_PORT in der Umgebung geht vor."""
    fest = os.environ.get("C3_PORT")
    ports = [fest] if fest else sorted(glob.glob(MUSTER))
    for port in ports:
        if os.path.exists(port):
            m = re.search(r"((?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2})", port)
            if not m:                                         # z. B. C3_PORT=/dev/ttyACM0: die MAC ueber by-id suchen
                m = next((re.search(r"((?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2})", q) for q in glob.glob(MUSTER)
                          if os.path.realpath(q) == os.path.realpath(port)), None)
            return port, m.group(1).upper() if m else "MAC unbekannt"
    return None, None


def lies_info(feld="INFO"):
    """INFO (oder ein anderes Feld) aus station.conf, so wie die Shell-Skripte es lesen."""
    r = subprocess.run(["bash", "-c", 'source "$1" && printf %s "${!2}"', "-", STATION, feld], capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else ""


def schreibe_info(text, feld="INFO"):
    """FELD="..." in station.conf ersetzen (Kommentar dahinter bleibt), sonst anhaengen. Liefert False, wenn es nicht ging."""
    wert = re.sub(r'([\\"$`])', r"\\\1", text)                 # in doppelten Anfuehrungszeichen schuetzen
    try:
        vorlage = STATION if os.path.exists(STATION) else STATION + ".beispiel"   # erster Start: Vorlage nehmen
        with open(vorlage) as f:
            alt = f.read()
        if vorlage != STATION:
            open(STATION, "w").close()
        neu, n = re.subn(rf'^{feld}=("(?:[^"\\]|\\.)*"|\S*)', lambda m: f'{feld}="{wert}"', alt, count=1, flags=re.M)
        if not n:
            neu = alt.rstrip("\n") + f'\n{feld}="{wert}"\n'
        if neu != alt:
            with open(STATION, "w") as f:
                f.write(neu)
        return True
    except OSError:
        return False


def loop_kopf(pfad):
    """Frequenz, Pegel, Symbolrate und Laenge aus dem Kopf einer Loop-Datei (video_hdr_t Version 3)."""
    with open(pfad, "rb") as f:
        h = f.read(104)
    if h[:8] != b"DATVVID1":
        return None
    _, symbole, baud = struct.unpack("<III", h[8:20])
    khz, amp = struct.unpack("<IH", h[96:102])
    return {"freq": khz / 1000, "amp": amp, "baud": baud, "sek": symbole / baud if baud else 0}


API_HILFE = """Fern-API der Bake-Oberflaeche (GET oder POST, Antwort JSON)
  /status                  Geraet, Bake-Zustand, Einstellungen, laeuft (ein Skript arbeitet gerade)
  /abfragen                Bake-Zustand am C3 abfragen (bake_status.sh, haelt eine laufende Bake 5 s an)
  /an   /aus               Bake ein (C3-Neustart) / aus bis zum naechsten Reset
  /kanal/NAME              QO-100-Kanal waehlen: W1..W3, N1..N14, 1..27 (setzt die Sendefrequenz)
  /set?freq=2403.75&amp=300&baud=333333&fec=3/4&ablage=174&sek=20&verz=PFAD&call=N0CALL&info=TEXT
                           Felder setzen (nur die genannten); Frequenz = Sendefrequenz, Ablage in kHz
  /loops                   vorhandene Loops (Datei, MHz, Pegel, S/s, Sekunden)
  /schreiben/DATEI         Loop schreiben und starten, DATEI wie in /loops (z. B. loops/loop_....bin)
  /bauen   /bauen_schreiben  Loop aus dem eingestellten Verzeichnis bauen (und schreiben)
  /log?ab=N                Protokollzeilen ab Nummer N
  /hilfe                   dieser Text
Befehle, die ein Skript starten, antworten sofort ("gestartet"); fertig ist es, wenn /status laeuft=false meldet."""


class Gui(tk.Tk):
    def __init__(self):
        super().__init__(className="bake_gui")                # WM_CLASS Bake_gui: passt zu StartupWMClass im Desktop-Starter
        self.title("ESP32-C3 DATV-Bake")
        try:                                                  # Fenster-Icon, dasselbe wie der Desktop-Starter
            self.iconphoto(True, tk.PhotoImage(file=os.path.join(HIER, "icons", "bake_gui.png")))
        except tk.TclError:
            pass
        leiste = tk.Menu(self)
        dienst = tk.Menu(leiste, tearoff=0)
        dienst.add_command(label="Autostart fuer den eingesteckten ESP32 installieren", command=lambda: self.dienst(True))
        dienst.add_command(label="Autostart fuer den eingesteckten ESP32 entfernen", command=lambda: self.dienst(False))
        dienst.add_command(label="Autostart fuer alle ESP32 entfernen (Dienst loeschen)", command=lambda: self.dienst(None))
        dienst.add_separator()
        dienst.add_command(label="Status des Dienstes", command=self.dienst_status)
        leiste.add_cascade(label="Dienst", menu=dienst)
        fw = tk.Menu(leiste, tearoff=0)                       # nur hier, nicht ueber die Fern-API
        fw.add_command(label="Firmware schreiben ...", command=self.firmware)
        fw.add_command(label="Flash sichern", command=lambda: self.starte([self.skript("bake_firmware.sh", "sichern")]))
        fw.add_command(label="Sicherung zurueckschreiben ...", command=self.firmware_zurueck)
        leiste.add_cascade(label="Firmware", menu=fw)
        hilfe = tk.Menu(leiste, tearoff=0)
        hilfe.add_command(label="Dokumentation", command=lambda: subprocess.Popen(["xdg-open", os.path.join(HIER, "doku.html")]))
        hilfe.add_command(label="Fernsteuerung (API): Befehle ...", command=self.api_hilfe)
        hilfe.add_command(label="Projekt auf GitHub (" + GITHUB.split("//")[1] + ")",
                          command=lambda: subprocess.Popen(["xdg-open", GITHUB]))
        leiste.add_cascade(label="Hilfe", menu=hilfe)
        self.configure(menu=leiste)
        self.conf = lade_conf()
        self.ausgabe = queue.Queue()
        self.laeuft = False                                   # ein Skript arbeitet gerade am C3
        self.steckt = None
        self.port = self.mac = None
        self.knoepfe = []
        self.zeilen, self.zeilen_weg = [], 0                  # Protokoll fuer /log (zeilen_weg: schon verworfene)
        self.api_aufruf = False                               # gerade laeuft ein API-Befehl (keine Dialoge)
        self.api_fehler = None
        self.api_auftraege = queue.Queue()                    # (Funktion, Ergebnis-Dict, Event) aus dem HTTP-Thread

        kopf = ttk.Frame(self)
        kopf.pack(fill="x", padx=8, pady=(6, 0))
        ttk.Label(kopf, text="Rufzeichen").pack(side="left", padx=(6, 4))
        self.call = tk.StringVar(value=lies_info("CALL"))     # CALL aus station.conf, wird dorthin zurueckgeschrieben
        e = ttk.Entry(kopf, textvariable=self.call, width=12, font=("TkDefaultFont", 13, "bold"))
        e.pack(side="left")
        for ereignis in ("<FocusOut>", "<Return>"):
            e.bind(ereignis, lambda ev: self.speichere_call())
        ttk.Label(kopf, text="steht im Testbild und im Loop (CALL in station.conf)").pack(side="left", padx=8)
        self.zeige_titel()

        oben = ttk.LabelFrame(self, text="Geraet und Bake")
        oben.pack(fill="x", padx=8, pady=4)
        self.geraet = ttk.Label(oben, text="...", width=62)
        self.geraet.grid(row=0, column=0, columnspan=4, sticky="w", padx=6, pady=2)
        self.bake = tk.Label(oben, text="Bake: unbekannt (Status abfragen)", anchor="w", font=("TkDefaultFont", 11, "bold"))
        self.bake.grid(row=1, column=0, columnspan=4, sticky="we", padx=6, pady=2)
        for n, (text, tun) in enumerate([("Status abfragen", self.status), ("Bake AN", self.an), ("Bake AUS", self.aus),
                                         ("Beenden", self.destroy)]):
            b = ttk.Button(oben, text=text, command=tun)
            b.grid(row=2, column=n, padx=4, pady=4, sticky="we")
            if text != "Beenden":
                self.knoepfe.append(b)
        self.auto = ttk.Label(oben, text="Autostart: ...")
        self.auto.grid(row=3, column=0, columnspan=3, sticky="w", padx=6, pady=2)
        self.auto_knopf = ttk.Button(oben, text="Autostart ...", command=lambda: self.dienst(not self.auto_an))
        self.auto_knopf.grid(row=3, column=3, padx=4, pady=4, sticky="we")
        self.auto_an = False
        self.takte = 0

        qo = ttk.LabelFrame(self, text="QO-100 Breitband-Transponder: Kanal anklicken setzt die Sendefrequenz")
        qo.pack(fill="x", padx=8, pady=4)
        self.raster = tk.Canvas(qo, height=150, background="#f4f6f8", highlightthickness=0)
        self.raster.pack(fill="x", padx=4, pady=2)
        self.raster_info = ttk.Label(qo, text="")
        self.raster_info.pack(anchor="w", padx=6, pady=(0, 3))
        self.kanal = None

        neu = ttk.LabelFrame(self, text="Neuer Loop aus einem Verzeichnis mit Bildern / Videos")
        neu.pack(fill="x", padx=8, pady=4)
        self.v = {k: tk.StringVar(value=str(self.conf[k])) for k in ("verz", "sek", "freq", "ablage", "amp", "baud", "fec")}
        self.kennung = tk.BooleanVar(value=bool(self.conf["kennung"]))
        ttk.Label(neu, text="Verzeichnis").grid(row=0, column=0, sticky="e", padx=4)
        self.verz = ttk.Combobox(neu, textvariable=self.v["verz"], width=52)   # Liste: die zuletzt benutzten Verzeichnisse
        self.verz.grid(row=0, column=1, columnspan=5, sticky="we", pady=2)
        self.verz.bind("<<ComboboxSelected>>", lambda e: self.merke(self.v["verz"].get()))
        ttk.Button(neu, text="Waehlen ...", command=self.waehle).grid(row=0, column=6, padx=4)
        schnell = ttk.Frame(neu)                              # Knoepfe 1..5: die letzten Verzeichnisse, 1 = neuestes
        schnell.grid(row=0, column=7, rowspan=7, sticky="ne", padx=(8, 4), pady=2)
        neu.columnconfigure(7, weight=1)
        self.schnell = []
        for n in range(5):
            b = ttk.Button(schnell, width=22, command=lambda n=n: self.nimm(n))
            b.pack(fill="x", pady=1)
            b.bind("<Enter>", lambda e, n=n: self.zeige_pfad(n))
            b.bind("<Leave>", lambda e: self.zeige_platz())
            self.schnell.append(b)
        self.merke(self.conf["verz"], speichern=False)
        ttk.Label(neu, text="Sekunden je Bild").grid(row=1, column=0, sticky="e", padx=4)
        ttk.Spinbox(neu, textvariable=self.v["sek"], from_=1, to=120, width=6).grid(row=1, column=1, sticky="w")
        ttk.Checkbutton(neu, text="Stations-Testbild vorweg", variable=self.kennung).grid(row=1, column=2, columnspan=3, sticky="w")
        ttk.Button(neu, text="Stationsdaten ...", command=self.station).grid(row=1, column=6, padx=4)
        self.unten_an = tk.BooleanVar(value=bool(self.conf["unten_an"]))
        self.info = tk.StringVar(value=lies_info())           # INFO aus station.conf, wird dorthin zurueckgeschrieben
        ttk.Checkbutton(neu, text="Text unten", variable=self.unten_an).grid(row=2, column=0, sticky="e", padx=4)
        e = ttk.Entry(neu, textvariable=self.info, width=40)
        e.grid(row=2, column=1, columnspan=4, sticky="we", pady=2)
        for ereignis in ("<FocusOut>", "<Return>"):
            e.bind(ereignis, lambda ev: self.speichere_info())
        ttk.Label(neu, text="INFO aus station.conf").grid(row=2, column=5, columnspan=2, sticky="w", padx=4)
        ttk.Label(neu, text="Sendefrequenz MHz").grid(row=3, column=0, sticky="e", padx=4)
        ttk.Entry(neu, textvariable=self.v["freq"], width=10).grid(row=3, column=1, sticky="w", pady=2)
        ttk.Label(neu, text="Pegel 1..480").grid(row=3, column=2, sticky="e", padx=4)
        ttk.Entry(neu, textvariable=self.v["amp"], width=6).grid(row=3, column=3, sticky="w")
        ttk.Label(neu, text="Symbolrate").grid(row=3, column=4, sticky="e", padx=4)
        ttk.Combobox(neu, textvariable=self.v["baud"], values=[str(r) for r in RATEN] + ["passend"], width=9,
                     state="readonly").grid(row=3, column=5, sticky="w")
        ttk.Label(neu, text="FEC").grid(row=4, column=0, sticky="e", padx=4)
        ttk.Combobox(neu, textvariable=self.v["fec"], values=["1/2", "2/3", "3/4", "5/6"], width=6,
                     state="readonly").grid(row=4, column=1, sticky="w", pady=2)
        ttk.Label(neu, text="Ablage kHz").grid(row=4, column=2, sticky="e", padx=4)
        ttk.Style().configure("Ablage.TCombobox", postoffset=(0, 0, 230, 0))   # Liste breiter als das schmale Feld
        self.ablage = ttk.Combobox(neu, textvariable=self.v["ablage"], width=6, postcommand=self.zeige_ablagen,
                                   style="Ablage.TCombobox")
        self.ablage.grid(row=4, column=3, sticky="w")         # Liste: gemerkte Ablagen, dahinter die MAC
        self.ablage.bind("<<ComboboxSelected>>", lambda e: self.v["ablage"].set(self.v["ablage"].get().split()[0]))
        for ereignis in ("<FocusOut>", "<Return>"):
            self.ablage.bind(ereignis, lambda e: self.merke_ablage())
        self.loop_text = ttk.Label(neu, text="")
        self.loop_text.grid(row=4, column=4, columnspan=3, sticky="w", padx=4)
        self.platz = ttk.Label(neu, text="")
        self.platz.grid(row=5, column=1, columnspan=6, sticky="w", padx=4)
        for var in (self.v["baud"], self.v["sek"]):
            var.trace_add("write", lambda *_: self.zeige_platz())
        for var in (self.v["freq"], self.v["ablage"]):
            var.trace_add("write", lambda *_: self.zeichne_raster())
        self.raster.bind("<Configure>", lambda e: self.zeichne_raster())
        b = ttk.Button(neu, text="Bauen und in den C3 schreiben", command=lambda: self.bauen(True))
        b.grid(row=6, column=1, columnspan=3, sticky="we", pady=4)
        self.knoepfe.append(b)
        b = ttk.Button(neu, text="Nur bauen", command=lambda: self.bauen(False))
        b.grid(row=6, column=4, columnspan=2, sticky="we", padx=4)
        self.knoepfe.append(b)

        lf = ttk.LabelFrame(self, text="Vorhandene Loops (Doppelklick: in den C3 schreiben und starten)")
        lf.pack(fill="both", expand=True, padx=8, pady=4)
        spalten = [("datei", "Datei", 330), ("freq", "MHz", 80), ("amp", "Pegel", 50), ("baud", "S/s", 70),
                   ("sek", "Laenge", 60), ("datum", "erzeugt", 100)]
        self.liste = ttk.Treeview(lf, columns=[s[0] for s in spalten], show="headings", height=7)
        for name, titel, breite in spalten:
            self.liste.heading(name, text=titel)
            self.liste.column(name, width=breite, anchor="w" if name == "datei" else "e")
        self.liste.tag_configure("aktiv", background="#cfe8cf")
        self.liste.pack(side="left", fill="both", expand=True, padx=4, pady=4)
        self.liste.bind("<Double-1>", lambda e: self.schreiben())
        rechts = ttk.Frame(lf)
        rechts.pack(side="left", fill="y", padx=4)
        b = ttk.Button(rechts, text="Schreiben + Start", command=self.schreiben)
        b.pack(fill="x", pady=4)
        self.knoepfe.append(b)
        ttk.Button(rechts, text="Liste neu", command=self.zeige_loops).pack(fill="x")
        ttk.Label(rechts, text="gruen: zuletzt\ngeschrieben").pack(pady=6)

        self.log = tk.Text(self, height=8, width=100, state="disabled", font=("TkFixedFont", 9))
        self.log.pack(fill="both", expand=True, padx=8, pady=4)

        self.protocol("WM_DELETE_WINDOW", self.destroy)
        self.zeige_loops()
        self.zeige_platz()
        self.takt()
        self.starte_api()

    # ---------- Anzeige ----------
    def schreibe(self, text):
        self.zeilen += text.splitlines()
        if len(self.zeilen) > 5000:                           # die aeltesten wegwerfen, Nummern bleiben gueltig
            self.zeilen_weg += len(self.zeilen) - 4000
            del self.zeilen[:-4000]
        self.log.configure(state="normal")
        self.log.insert("end", text)
        self.log.see("end")
        self.log.configure(state="disabled")

    def melde(self, art, text):
        """Hinweis an den Bediener: als Dialog, bei einem API-Befehl als Fehlertext der Antwort."""
        if self.api_aufruf:
            self.api_fehler = text
        else:
            getattr(messagebox, art)("Bake", text)

    def setze_bake(self, text, farbe):
        self.bake.configure(text=text, fg=farbe)

    def zeige_platz(self):
        try:
            baud = int(self.v["baud"].get())
            self.platz.configure(text=f"in den Flash passen {SYMBOLE // baud} s = {SYMBOLE // baud // int(self.v['sek'].get())} Bilder")
        except (ValueError, ZeroDivisionError):
            self.platz.configure(text="Symbolrate: die hoechste, bei der alle Bilder passen (unter 100 kS/s unsicher im Empfang)")

    def loop_freq(self):
        """Frequenz, die in den Loop kommt: Sendefrequenz minus Ablage dieses C3; None bei unlesbarer Eingabe."""
        try:
            return float(self.v["freq"].get()) - float(self.v["ablage"].get()) / 1000
        except ValueError:
            return None

    def zeige_ablagen(self):
        self.ablage.configure(values=[f"{a}   {mac}" + ("  (eingesteckt)" if mac == self.mac else "")
                                      for mac, a in sorted(self.conf["ablagen"].items())])

    def merke_ablage(self):
        """Den Wert im Feld fuer den eingesteckten ESP32 merken."""
        try:
            wert = f"{float(self.v['ablage'].get()):g}"
        except ValueError:
            return
        if self.mac and ":" in self.mac and self.conf["ablagen"].get(self.mac) != wert:
            self.conf["ablagen"][self.mac] = wert
            self.schreibe(f"[{time.strftime('%H:%M:%S')}] Ablage {wert} kHz fuer {self.mac} gemerkt.\n")
            self.speichere()

    def zeichne_raster(self):
        c = self.raster
        c.delete("all")
        links, rechts = 100, max(c.winfo_width(), 600) - 16
        x = lambda f: links + (f - 2400.9) / 9.2 * (rechts - links)
        zeile = [(30, 54), (60, 84), (90, 114)]
        try:
            soll = float(self.v["freq"].get())
        except ValueError:
            soll = None
        c.create_rectangle(x(2407.5), 22, x(2410.05), 128, fill="#dff0e2", outline="")   # bevorzugt fuer schmale Signale
        for f in range(2401, 2411):
            c.create_line(x(f), 22, x(f), 128, fill="#c4c9cf")
            c.create_text(x(f), 10, text=str(f), fill="#404850", font=("TkDefaultFont", 8))
            c.create_text(x(f), 140, text=f"{f + QO_DL:.1f}", fill="#404850", font=("TkDefaultFont", 8))
        for y, text in ((10, "TX MHz"), (42, "1M"), (72, "250-500k"), (102, "33-125k"), (140, "DL MHz")):
            c.create_text(links - 8, y, text=text, anchor="e", fill="#404850", font=("TkDefaultFont", 8))
        c.create_line(x(2402), 22, x(2402), 128, fill="#a04060", dash=(4, 3))
        c.create_text(x(2402) - 4, 72, text="Bake", anchor="e", fill="#a04060", font=("TkDefaultFont", 8))
        for n, (name, mitte, breite, z, _) in enumerate(KANAELE):
            gewaehlt = name == self.kanal and soll is not None and abs(mitte - soll) < 0.0005
            marke = f"k{n}"
            c.create_rectangle(x(mitte - breite / 2), zeile[z][0], x(mitte + breite / 2), zeile[z][1], tags=marke,
                               fill="#ffb347" if gewaehlt else "#d6e9d8" if mitte >= 2407.74 and z else "#dfe6f0",
                               outline="#b05000" if gewaehlt else "#8894a4", width=2 if gewaehlt else 1)
            c.create_text(x(mitte), sum(zeile[z]) / 2, text=name, tags=marke, fill="#203040",
                          font=("TkDefaultFont", 7 if z == 2 else 8))
            c.tag_bind(marke, "<Button-1>", lambda e, n=n: self.waehle_kanal(n))
        if soll is not None and 2400.9 <= soll <= 2410.1:
            c.create_line(x(soll), 20, x(soll), 130, fill="#d00000", width=2)
        loop = self.loop_freq()
        if loop is None:
            text = "Sendefrequenz oder Ablage ist keine Zahl."
        else:
            wo = f"QO-100: Downlink {soll + QO_DL:.3f} MHz" if 2401.5 <= soll <= 2409.5 else "ausserhalb des QO-100-Transponders"
            kanal = next((f", Kanal {k[0]} ({k[4]})" for k in KANAELE if k[0] == self.kanal and abs(k[1] - soll) < 0.0005), "")
            text = f"Senden auf {soll:.3f} MHz ({wo}{kanal})"
            self.loop_text.configure(text=f"im Loop: {loop:.3f} MHz" + (f"   ({self.mac})" if self.mac else ""))
        self.raster_info.configure(text=text)

    def waehle_kanal(self, n):
        self.kanal = KANAELE[n][0]
        self.v["freq"].set(f"{KANAELE[n][1]:.3f}")

    def zeige_loops(self):
        self.liste.delete(*self.liste.get_children())
        dateien = []
        for verz in (os.path.join(HIER, "loops"), HIER):
            if os.path.isdir(verz):
                dateien += [os.path.join(verz, d) for d in os.listdir(verz) if d.endswith(".bin")]
        for pfad in sorted(dateien, key=os.path.getmtime, reverse=True):
            kopf = loop_kopf(pfad)
            if kopf:
                self.liste.insert("", "end", iid=pfad, tags=("aktiv",) if pfad == self.conf["zuletzt"] else (), values=(
                    os.path.relpath(pfad, HIER), f"{kopf['freq']:.3f}", kopf["amp"], kopf["baud"], f"{kopf['sek']:.0f} s",
                    time.strftime("%d.%m. %H:%M", time.localtime(os.path.getmtime(pfad)))))

    def zeige_automatik(self):
        geraete = dienst_geraete()
        aktiv = bool(geraete) and systemctl("is-enabled", DIENST)[1] == "enabled"
        self.auto_an = aktiv and self.mac in geraete
        if self.auto_an:
            text, farbe = "Autostart EIN: Einstecken dieses ESP32 startet die Oberflaeche", "#007000"
        elif aktiv:
            text, farbe = f"Autostart nur fuer andere ESP32 ({', '.join(geraete)})", "#b06000"
        else:
            text, farbe = "Autostart AUS: Einstecken startet nichts", "#606060"
        self.auto.configure(text=text, foreground=farbe)
        self.auto_knopf.configure(text="Autostart AUS" if self.auto_an else "Autostart EIN")

    def dienst(self, an):
        """an True/False: den eingesteckten ESP32 in den Autostart-Dienst aufnehmen / herausnehmen; None: Dienst loeschen."""
        geraete = dienst_geraete()
        if an is None:
            geraete = {}
        else:
            port = next((q for q in glob.glob(MUSTER) if self.mac and self.mac in q.upper()), None)
            if not port:
                self.melde("showwarning", "Dafuer muss der ESP32 eingesteckt sein (der Dienst merkt sich seine MAC).")
                return
            if an:
                geraete[self.mac] = port
            else:
                geraete.pop(self.mac, None)
        meldung = dienst_schreibe(geraete)
        self.schreibe(f"\n[{time.strftime('%H:%M:%S')}] Autostart-Dienst {DIENST}: "
                      + (f"eingerichtet fuer {', '.join(geraete)}" if geraete else "entfernt") + f"\n{meldung}\n")
        self.zeige_automatik()

    def dienst_status(self):
        geraete = dienst_geraete()
        self.schreibe(f"\n[{time.strftime('%H:%M:%S')}] Autostart-Dienst {DIENST}\n"
                      + (f"Datei: {EINHEIT}\n" + "".join(f"  ESP32 {mac}\n" for mac in geraete)
                         + "\n".join(systemctl("status", "--no-pager", "--lines=0", DIENST)[1].splitlines()[:4]) + "\n"
                         if geraete else "nicht eingerichtet (Menue Dienst: Autostart installieren).\n"))

    def takt(self):
        if self.takte % 10 == 0:                              # alle 3 s: jemand kann den Dienst auch anderswo schalten
            self.zeige_automatik()
        self.takte += 1
        if getattr(self, "nach_vorn", False):                 # ein zweiter Start hat sich gemeldet
            self.nach_vorn = False
            self.deiconify()
            self.lift()
            self.attributes("-topmost", True)
            self.after(500, lambda: self.attributes("-topmost", False))
            self.schreibe(f"[{time.strftime('%H:%M:%S')}] Die Oberflaeche laeuft schon: Fenster nach vorn geholt.\n")
        while not self.api_auftraege.empty():
            tun, ergebnis, fertig = self.api_auftraege.get()
            self.api_aufruf, self.api_fehler = True, None
            try:
                ergebnis.update(tun() or {})
                if self.api_fehler:
                    ergebnis.update(ok=False, fehler=self.api_fehler)
            except Exception as e:                            # Fehler im Befehl: an den Aufrufer, Fenster laeuft weiter
                ergebnis.update(ok=False, fehler=f"{type(e).__name__}: {e}")
            finally:
                self.api_aufruf = False
                fertig.set()
        port, mac = finde_geraet()
        steckt = port is not None
        if mac and mac != self.mac:                           # ein (anderer) ESP32: seine gemerkte Ablage einstellen
            self.port, self.mac = port, mac
            if self.steckt:                                   # Geraetezeile unten neu schreiben
                self.steckt = None
            self.zeige_automatik()
            if mac in self.conf["ablagen"]:
                self.v["ablage"].set(self.conf["ablagen"][mac])
            else:
                self.v["ablage"].set("0")
                self.schreibe(f"[{time.strftime('%H:%M:%S')}] Neuer ESP32 {mac}: Ablage noch nicht bekannt, steht auf 0. "
                              "Empfangsfrequenz messen und die Differenz in kHz bei \"Ablage kHz\" eintragen.\n")
        elif port:
            self.port = port
        if steckt != self.steckt:                             # eingesteckt / abgezogen
            jetzt = time.strftime("%H:%M:%S")
            if steckt:
                self.geraet.configure(text=f"C3 eingesteckt seit {jetzt}  ({os.path.basename(os.path.realpath(port))}, {mac})")
                if self.steckt is False:
                    self.setze_bake("Bake: startet nach dem Einstecken von selbst (Status abfragen)", "#b06000")
                    self.schreibe(f"[{jetzt}] C3 eingesteckt: die Bake laeuft von selbst an, wenn ein Loop im Flash liegt.\n")
            else:
                self.geraet.configure(text=f"C3 nicht eingesteckt (seit {jetzt})")
                if not self.laeuft:                           # waehrend eines Resets meldet er sich kurz ab
                    self.setze_bake("Bake: kein Geraet", "#808080")
                    if self.steckt:
                        self.schreibe(f"[{jetzt}] C3 abgezogen.\n")
            self.steckt = steckt
        while not self.ausgabe.empty():
            art, wert = self.ausgabe.get()
            if art == "text":
                self.schreibe(wert)
                m = re.search(r"Bake (?:laeuft auf|AN:) ([\d.]+) MHz", wert)
                if m:                                         # der C3 meldet die Loop-Frequenz; gesendet wird um die Ablage hoeher
                    try:
                        ablage = float(self.v["ablage"].get())
                    except ValueError:
                        ablage = 0
                    loop = float(m.group(1))
                    self.setze_bake(f"Bake SENDET auf {loop + ablage / 1000:.3f} MHz" + (
                        f"  (im Loop korrigiert: {loop:.3f}, Ablage {ablage:g} kHz)" if ablage else ""), "#007000")
                elif "Bake AUS" in wert:
                    self.setze_bake("Bake AUS" + (" (kein Loop im C3)" if "ERR beacon" in wert else " bis zum naechsten Reset"), "#b00000")
                elif "Keine Antwort vom C3" in wert or "waiting for download" in wert:
                    self.setze_bake("C3 antwortet nicht (Download-Modus?): Bake AN versuchen", "#b00000")
            else:                                             # ("fertig", Funktion oder None)
                self.laeuft = False
                for b in self.knoepfe:
                    b.configure(state="normal")
                if wert:
                    wert()
                self.zeige_loops()
        self.after(300, self.takt)

    # ---------- Skripte ausfuehren ----------
    def starte(self, schritte, danach=None):
        """schritte: Liste von Befehlen (oder Funktionen, die einen Befehl liefern); nacheinander, bis einer scheitert."""
        if self.laeuft:
            self.api_fehler = self.api_fehler or "Es laeuft gerade ein anderes Skript."
            return
        if not finde_geraet()[0] and any(not callable(s) and "bake_video" not in s[0] for s in schritte[:1]):
            self.melde("showwarning", "Der C3 ist nicht eingesteckt.")
            return
        self.laeuft = True
        for b in self.knoepfe:
            b.configure(state="disabled")

        def arbeite():
            ok = True
            for schritt in schritte:
                befehl = schritt() if callable(schritt) else schritt
                if not befehl:
                    ok = False
                    break
                self.ausgabe.put(("text", f"\n[{time.strftime('%H:%M:%S')}] $ {' '.join(os.path.relpath(b, HIER) if b.startswith(HIER) else b for b in befehl)}\n"))
                p = subprocess.Popen(befehl, cwd=HIER, env=dict(os.environ, **({"C3_PORT": self.port} if self.port else {})),
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
                for zeile in p.stdout:
                    zeile = zeile.split("\r")[-1]              # vom Schreibfortschritt nur den letzten Stand je Zeile
                    if zeile.strip():
                        self.ausgabe.put(("text", zeile if zeile.endswith("\n") else zeile + "\n"))
                if p.wait() != 0 and "bake_status" not in befehl[0] and "bake_aus" not in befehl[0]:
                    self.ausgabe.put(("text", f"-> beendet mit Fehler {p.returncode}\n"))
                    ok = False
                    break
            self.ausgabe.put(("fertig", danach if ok else None))

        threading.Thread(target=arbeite, daemon=True).start()

    def skript(self, name, *args):
        return [os.path.join(HIER, name), *args]

    def status(self):
        self.starte([self.skript("bake_status.sh")])

    def an(self):
        self.starte([self.skript("bake_an.sh")])

    def aus(self):
        self.starte([self.skript("bake_aus.sh")], lambda: self.setze_bake("Bake AUS bis zum naechsten Reset", "#b00000"))

    # ---------- Einstellungen ----------
    def speichere(self):
        self.conf.update({k: var.get() for k, var in self.v.items()})
        self.conf["kennung"] = self.kennung.get()
        self.conf["unten_an"] = self.unten_an.get()
        if self.mac and ":" in self.mac:
            try:
                self.conf["ablagen"][self.mac] = f"{float(self.v['ablage'].get()):g}"
            except ValueError:
                pass
        self.speichere_info()
        with open(CONF, "w") as f:
            json.dump(self.conf, f, indent=1, ensure_ascii=False)

    def merke(self, verz, speichern=True):
        """Neues Verzeichnis an die Spitze der letzten fuenf setzen, Auswahlliste und Knoepfe 1..5 beschriften.
        Ein schon gemerktes behaelt seinen Platz, damit die Knoepfe nicht unter der Maus wandern."""
        verz = verz.rstrip("/")
        if verz and verz not in self.conf["verlauf"]:
            self.conf["verlauf"] = ([verz] + self.conf["verlauf"])[:5]
        self.verz.configure(values=self.conf["verlauf"])
        for n, b in enumerate(self.schnell):
            pfad = self.conf["verlauf"][n] if n < len(self.conf["verlauf"]) else ""
            name = os.path.basename(pfad)
            b.configure(text=f"{n + 1}  {name if len(name) <= 18 else name[:17] + '…'}" if pfad else f"{n + 1}  –",
                        state="normal" if pfad else "disabled")
        if speichern:
            self.speichere()

    def nimm(self, n):
        self.v["verz"].set(self.conf["verlauf"][n])
        self.merke(self.conf["verlauf"][n])

    def zeige_pfad(self, n):
        if n < len(self.conf["verlauf"]):
            self.platz.configure(text=self.conf["verlauf"][n])

    def speichere_info(self):
        if self.info.get() != lies_info() and not schreibe_info(self.info.get()):
            self.schreibe("station.conf liess sich nicht schreiben: der Text gilt nur fuer diesen Lauf.\n")

    def zeige_titel(self):
        self.title("ESP32-C3 DATV-Bake" + (" – " + self.call.get() if self.call.get() else ""))

    def speichere_call(self):
        call = self.call.get().strip().upper()
        self.call.set(call)
        self.zeige_titel()
        if call != lies_info("CALL") and not schreibe_info(call, "CALL"):
            self.schreibe("station.conf liess sich nicht schreiben: das Rufzeichen gilt nicht fuer den Loop.\n")

    def waehle(self):
        verz = filedialog.askdirectory(initialdir=self.v["verz"].get() or HIER, title="Verzeichnis mit Bildern / Videos")
        if verz:
            self.v["verz"].set(verz)
            self.merke(verz)

    def station(self):
        if not os.path.exists(STATION) and os.path.exists(STATION + ".beispiel"):   # erster Start: Vorlage kopieren
            with open(STATION + ".beispiel") as f, open(STATION, "w") as g:
                g.write(f.read())
        subprocess.Popen(["xdg-open", STATION])

    # ---------- Loop bauen / schreiben ----------
    def bauen(self, schreiben):
        verz, baud = self.v["verz"].get().rstrip("/"), self.v["baud"].get()
        try:
            sek, amp, freq = int(self.v["sek"].get()), int(self.v["amp"].get()), self.loop_freq()
            if not (1 <= sek <= 300 and 1 <= amp <= 480 and 2300 <= freq <= 2450):
                raise ValueError
        except (ValueError, TypeError):
            self.melde("showerror", "Bitte pruefen: Sekunden 1..300, Pegel 1..480, Frequenz 2300..2450 MHz (Dezimalpunkt), Ablage in kHz.")
            return
        freq = f"{freq:.3f}".rstrip("0").rstrip(".")           # Loop-Frequenz, z. B. 2344.826 oder 2345
        # gewaehlter QO-100-Kanal fuer den Dateinamen: N2, W1, schmale Kanaele als K20; leer, wenn die Frequenz nicht dazu passt
        kanal = next((("K" if k[0].isdigit() else "") + k[0] + "_" for k in KANAELE
                      if k[0] == self.kanal and abs(k[1] - float(self.v["freq"].get())) < 0.0005), "")
        if not os.path.isdir(verz):
            self.melde("showerror", f"Verzeichnis nicht gefunden:\n{verz}")
            return
        self.merke(verz)
        name = re.sub(r"[^A-Za-z0-9_-]", "_", os.path.basename(verz))
        video = os.path.join(HIER, "media", f"folge_{name}.mp4")
        ziel = {}

        def loop_befehl():                                    # erst wenn das Video fertig ist: Laenge und Symbolrate festlegen
            dauer = int(float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", video],
                                             capture_output=True, text=True).stdout or 0))
            rate = int(baud) if baud.isdigit() else next((r for r in RATEN if SYMBOLE // r >= dauer), RATEN[-1])
            laenge = min(dauer, SYMBOLE // rate)
            if laenge < dauer:
                self.ausgabe.put(("text", f"Achtung: das Video hat {dauer} s, bei {rate} S/s passen nur {laenge} s in den Flash: der Rest fehlt im Loop.\n"))
            ziel["loop"] = os.path.join(HIER, "loops", f"loop_folge_{name}_{kanal}{freq}_{rate}_{sek}s_amp{amp}.bin")
            return self.skript("bake_neu.sh", "-v", video, "-s", "0", "-t", str(laenge), "-f", freq, "-a", str(amp),
                               "-b", str(rate), "-r", self.v["fec"].get(), "-F", "normal" if rate >= 250000 else "short",
                               "-o", ziel["loop"], *([] if schreiben else ["-n"]))

        def fertig():
            if schreiben:
                self.conf["zuletzt"] = ziel["loop"]
                self.speichere()

        video_befehl = self.skript("bake_video.sh", "-V", verz, "-d", str(sek), "-o", video, *(["-k"] if self.kennung.get() else []),
                                   "-u", self.info.get().strip() if self.unten_an.get() else "")
        self.starte([video_befehl, loop_befehl], fertig)

    def schreiben(self, datei=None):
        wahl = [os.path.join(HIER, datei)] if datei else self.liste.selection()
        if not wahl:
            self.melde("showinfo", "Erst einen Loop in der Liste anklicken.")
            return
        pfad = wahl[0]

        def fertig():
            self.conf["zuletzt"] = pfad
            self.speichere()

        self.starte([self.skript("bake_schreiben.sh", pfad)], fertig)


    # ---------- Firmware ----------
    def firmware(self):
        """Gesamtabbild waehlen, erst pruefen (-n), nach Rueckfrage sichern und schreiben."""
        datei = filedialog.askopenfilename(title="Firmware-Gesamtabbild fuer Adresse 0x0", initialdir=os.path.expanduser("~/Downloads"),
                                           filetypes=[("Firmware", "*.bin"), ("alle Dateien", "*")])
        if not datei:
            return

        def fragen():
            if messagebox.askyesno("Bake", f"{os.path.basename(datei)} in den C3 schreiben?\n\n"
                                   "Vorher wird der ganze Flash nach sicherung/ gesichert. Einstellungen und Loop bleiben erhalten.\n"
                                   "Danach startet der C3 neu und sendet sofort (Antenne oder Abschluss anschliessen).",
                                   icon="warning", default="no"):
                self.starte([self.skript("bake_firmware.sh", "-y", datei)])

        self.starte([self.skript("bake_firmware.sh", "-n", datei)], fragen)

    def firmware_zurueck(self):
        datei = filedialog.askopenfilename(title="Sicherung zurueckschreiben", initialdir=os.path.join(HIER, "sicherung"),
                                           filetypes=[("Sicherung", "c3_*.bin"), ("alle Dateien", "*")])
        if datei and messagebox.askyesno("Bake", f"{os.path.basename(datei)} komplett zurueckschreiben (Firmware, Einstellungen, Loop)?\n\n"
                                         "Danach startet der C3 neu und sendet sofort.", icon="warning", default="no"):
            self.starte([self.skript("bake_firmware.sh", "-y", "zurueck", datei)])

    # ---------- Fern-API ----------
    def api_hilfe(self):
        """Hilfe-Fenster: Adresse, Zustand und alle Befehle der Fern-API."""
        port = int(self.conf.get("api_port") or 0)
        ips = subprocess.run(["hostname", "-I"], capture_output=True, text=True).stdout.split()
        ips = [a for a in ips if ":" not in a][:1] or ["127.0.0.1"]   # die erste ist die Netzkarte, danach VM-/Docker-Bruecken
        rechner = os.uname().nodename
        if getattr(self, "api", None):
            stand = (f"Die API laeuft auf Port {port}, erreichbar als http://{rechner}:{port}/ "
                     f"oder {', '.join(f'http://{a}:{port}/' for a in ips)}")
        elif port:
            stand = f"Die API ist eingeschaltet (Port {port}), aber nicht gestartet: Port belegt? Siehe Protokoll."
        else:
            stand = 'Die API ist aus ("api_port": 0 in gui.conf). Einschalten: z. B. "api_port": 8120, Oberflaeche neu starten.'
        text = f"""{stand}

Nur aus dem eigenen Netz (private Adressen und localhost), ohne Kennwort: wer im Netz ist, kann den Sender
einschalten. Abschalten: "api_port": 0 in gui.conf. Jeder Befehl erscheint hier im Protokoll als "Fern-API: ...".

Befehlsskript (auf jedem Rechner im Netz, braucht curl und python3):
  ./bake_api.sh -H {rechner} status                  Zustand als JSON
  ./bake_api.sh -H {rechner} an | aus | abfragen     wartet, bis das Skript fertig ist, zeigt das Protokoll
  ./bake_api.sh -H {rechner} kanal N2                QO-100-Kanal waehlen
  ./bake_api.sh -H {rechner} set amp=300 ablage=174  Felder setzen
  ./bake_api.sh -H {rechner} loops                   vorhandene Loops
  ./bake_api.sh -H {rechner} schreiben loops/X.bin   Loop schreiben und starten
  ./bake_api.sh -H {rechner} bauen_schreiben         Loop aus dem eingestellten Verzeichnis bauen und schreiben
  Rechner auch per BAKE_API={rechner}:{port or 8120}

Ohne Skript, mit curl:
  curl http://{rechner}:{port or 8120}/status
  curl -X POST http://{rechner}:{port or 8120}/an
  curl "http://{rechner}:{port or 8120}/set?freq=2403.75&amp=480"

{API_HILFE}
"""
        w = tk.Toplevel(self)
        w.title("Fernsteuerung (API)")
        t = tk.Text(w, width=118, height=36, font=("DejaVu Sans Mono", 9), wrap="none")   # TkFixedFont ist hier nicht fest
        t.insert("1.0", text)
        t.configure(state="disabled")
        t.pack(fill="both", expand=True, padx=8, pady=(8, 4))
        unten = ttk.Frame(w)
        unten.pack(fill="x", padx=8, pady=(0, 8))
        ttk.Button(unten, text="Ausfuehrlich in der Dokumentation",
                   command=lambda: subprocess.Popen(["xdg-open", "file://" + os.path.join(HIER, "doku.html") + "#api"])).pack(side="left")
        ttk.Button(unten, text="Schliessen", command=w.destroy).pack(side="right")

    def starte_api(self):
        port = int(self.conf.get("api_port") or 0)
        if not port:
            return
        gui = self

        class Anfrage(BaseHTTPRequestHandler):
            def log_message(self, *args):                     # kein Rauschen auf der Konsole
                pass

            def do_GET(self):
                try:
                    if not ipaddress.ip_address(self.client_address[0]).is_private:   # nur eigenes Netz / localhost
                        return self.antworte(403, {"ok": False, "fehler": "nur aus dem eigenen Netz"})
                except ValueError:
                    return self.antworte(403, {"ok": False, "fehler": "unbekannte Adresse"})
                teile = urllib.parse.urlsplit(self.path)
                pfad = urllib.parse.unquote(teile.path).strip("/")
                werte = {k: v[-1] for k, v in urllib.parse.parse_qs(teile.query).items()}
                if self.command == "POST" and int(self.headers.get("Content-Length") or 0):
                    roh = self.rfile.read(int(self.headers["Content-Length"])).decode("utf-8", "replace")
                    try:
                        werte.update(json.loads(roh))
                    except ValueError:
                        werte.update({k: v[-1] for k, v in urllib.parse.parse_qs(roh).items()})
                if pfad in ("", "hilfe"):
                    return self.antworte(200, API_HILFE + "\n", text=True)
                ergebnis, fertig = {"ok": True}, threading.Event()
                gui.api_auftraege.put((lambda: gui.api_befehl(pfad, werte), ergebnis, fertig))
                if not fertig.wait(10):
                    return self.antworte(504, {"ok": False, "fehler": "Oberflaeche antwortet nicht"})
                self.antworte(404 if ergebnis.get("unbekannt") else 200 if ergebnis["ok"] else 409, ergebnis)

            do_POST = do_GET

            def antworte(self, code, daten, text=False):
                roh = (daten if text else json.dumps(daten, ensure_ascii=False, indent=1) + "\n").encode()
                self.send_response(code)
                self.send_header("Content-Type", "text/plain; charset=utf-8" if text else "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(roh)))
                self.end_headers()
                self.wfile.write(roh)

        try:
            self.api = ThreadingHTTPServer(("", port), Anfrage)
        except OSError as e:
            self.schreibe(f"Fern-API: Port {port} nicht frei ({e.strerror}), API aus.\n")
            return
        self.api.daemon_threads = True
        threading.Thread(target=self.api.serve_forever, daemon=True).start()
        self.schreibe(f"Fern-API auf Port {port} (nur eigenes Netz): curl http://{os.uname().nodename}:{port}/hilfe\n")

    def api_status(self):
        loop = self.loop_freq()
        return {"steckt": bool(self.steckt), "port": self.port, "mac": self.mac, "bake": self.bake.cget("text"),
                "laeuft": self.laeuft, "freq": self.v["freq"].get(), "ablage_khz": self.v["ablage"].get(),
                "loop_freq": None if loop is None else round(loop, 3), "kanal": self.kanal, "amp": self.v["amp"].get(),
                "baud": self.v["baud"].get(), "fec": self.v["fec"].get(), "sek": self.v["sek"].get(),
                "verz": self.v["verz"].get(), "call": self.call.get(), "info": self.info.get(),
                "zuletzt": os.path.relpath(self.conf["zuletzt"], HIER) if self.conf["zuletzt"] else "",
                "autostart": self.auto_an, "log_zeilen": self.zeilen_weg + len(self.zeilen)}

    def api_befehl(self, pfad, werte):
        """Ein API-Befehl, im Tk-Thread. Liefert die Felder der Antwort."""
        befehl, _, rest = pfad.partition("/")
        if befehl == "status":
            return self.api_status()
        if befehl in ("abfragen", "an", "aus", "bauen", "bauen_schreiben", "schreiben"):
            if befehl == "schreiben":
                ziel = os.path.realpath(os.path.join(HIER, rest))
                if not rest.endswith(".bin") or not ziel.startswith(HIER + os.sep) or not os.path.isfile(ziel):
                    return {"ok": False, "fehler": f"Loop nicht gefunden: {rest or '(keiner genannt)'}"}
            {"abfragen": self.status, "an": self.an, "aus": self.aus, "bauen": lambda: self.bauen(False),
             "bauen_schreiben": lambda: self.bauen(True), "schreiben": lambda: self.schreiben(rest)}[befehl]()
            if not self.laeuft and not self.api_fehler:
                self.api_fehler = "nicht gestartet"
            self.schreibe(f"[{time.strftime('%H:%M:%S')}] Fern-API: {pfad}\n")
            return {"gestartet": befehl}
        if befehl == "kanal":
            n = next((i for i, k in enumerate(KANAELE) if k[0].upper() == rest.upper().lstrip("K") or k[0].upper() == rest.upper()), None)
            if n is None:
                return {"ok": False, "fehler": f"Kanal unbekannt: {rest} (W1..W3, N1..N14, 1..27)"}
            self.waehle_kanal(n)
            return self.api_status()
        if befehl == "set":
            erlaubt = {"freq", "amp", "baud", "fec", "ablage", "sek", "verz", "call", "info"}
            falsch = set(werte) - erlaubt
            if falsch:
                return {"ok": False, "fehler": f"unbekannte Felder: {', '.join(sorted(falsch))}"}
            for k, w in werte.items():
                w = str(w)
                if k == "call":
                    self.call.set(w)
                    self.speichere_call()
                elif k == "info":
                    self.info.set(w)
                    self.speichere_info()
                else:
                    self.v[k].set(w)                          # der Kanal im Raster gilt nur, solange die Frequenz passt
            if "ablage" in werte:
                self.merke_ablage()
            self.speichere()
            return self.api_status()
        if befehl == "loops":
            liste = []
            for iid in self.liste.get_children():
                datei, mhz, amp, baud, sek, zeit = self.liste.item(iid, "values")
                liste.append({"datei": datei, "mhz": float(mhz), "amp": int(amp), "baud": int(baud),
                              "sek": int(sek.split()[0]), "erzeugt": zeit, "zuletzt": iid == self.conf["zuletzt"]})
            return {"loops": liste}
        if befehl == "log":
            ab = max(int(werte.get("ab", 0) or 0), self.zeilen_weg)
            return {"ab": ab, "zeilen": self.zeilen[ab - self.zeilen_weg:], "naechste": self.zeilen_weg + len(self.zeilen)}
        return {"ok": False, "unbekannt": True, "fehler": f"unbekannter Befehl: {pfad} (siehe /hilfe)"}


if __name__ == "__main__":
    sperre = open(os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "bake_gui.lock"), "a+")
    try:
        fcntl.flock(sperre, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:                                           # laeuft schon (jeder Reset des C3 zaehlt als neues
        sperre.seek(0)                                        # Einstecken): das vorhandene Fenster nach vorn holen
        try:
            os.kill(int(sperre.read().strip()), signal.SIGUSR1)
        except (ValueError, OSError):
            pass
        print("bake_gui.py laeuft schon.")
        sys.exit(0)
    sperre.seek(0)
    sperre.truncate()
    sperre.write(str(os.getpid()))
    sperre.flush()
    gui = Gui()
    signal.signal(signal.SIGUSR1, lambda *_: setattr(gui, "nach_vorn", True))
    gui.mainloop()
