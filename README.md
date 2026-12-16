# ps_mkv2mp4
Converteix mkv a mp4
# MKV -> MP4 Conversor Ràpid (PowerShell GUI)

![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?style=flat-square&logo=powershell&logoColor=white)
![Plataforma](https://img.shields.io/badge/Plataforma-Windows%2010%2F11-0078D6?style=flat-square&logo=windows&logoColor=white)
![Motor](https://img.shields.io/badge/Motor-FFmpeg-007808?style=flat-square&logo=ffmpeg&logoColor=white)
![Llicència](https://img.shields.io/badge/Llicència-MIT-green?style=flat-square)

Utilitat d'escriptori lleugera en PowerShell (Windows Forms) amb suport **Drag & Drop** per convertir fitxers `.mkv` a contenidor `.mp4`. Permet fer un remux instantani sense pèrdua de qualitat o activar el **Mode avançat** per reescalar i ajustar el pes del vídeo per a plataformes com **Bluesky** o **Twitter/X** aprofitant l'acceleració per maquinari disponible.

---

## Característiques principals

* **Finestra Drag & Drop:** Arrossega un o diversos fitxers `.mkv` directament sobre la finestra (o fes-hi clic per seleccionar-los).
* **Mode simple (per defecte):** Copia directament els fluxos de vídeo i àudio (`-c:v copy -c:a copy`) dins un contenidor `.mp4` amb `+faststart`, sense re-codificar ni perdre qualitat.
* **Mode avançat amb detecció de pes:** Analitza automàticament la mida en MB i la durada de cada fitxer per calcular el bitrate òptim i evitar superar el límit de la plataforma escollida (sense inflar fitxers que ja són lleugers).
* **Perfils de resolució i xarxes socials:** Sortida sempre en `.mp4` (H.264 `yuv420p` + àudio AAC) a **480p**, **720p** o **1080p**.
* **Detecció automàtica de GPU:** Prova en arrencar la disponibilitat real de codificadors per maquinari en ordre de prioritat:
  1. **NVIDIA NVENC** (`h264_nvenc`)
  2. **AMD AMF** (`h264_amf`)
  3. **Intel QuickSync** (`h264_qsv`)
  4. **CPU Software** (`libx264`, com a alternativa automàtica)
* **Interfície nítida High-DPI:** Escalada correctament en monitors 2K/4K sense text borrós.

---

## Requisits

* **Sistema operatiu:** Windows 10 o Windows 11 amb **PowerShell 5.1** o superior.
* **FFmpeg:** Cal tenir `ffmpeg.exe` (i recomanablement `ffprobe.exe`) a la mateixa carpeta de l'script o registrat a la variable d'entorn `PATH`.

---

## Ús ràpid

1. Col·loca `ffmpeg.exe` i `ffprobe.exe` al costat de l'script `.ps1` (o assegura't que siguin al `PATH`).
2. Executa l'script amb clic dret -> **Executa amb PowerShell**, o des d'un terminal:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\Convert-MkvToMp4.ps1