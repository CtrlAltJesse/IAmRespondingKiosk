# IAmRespondingKiosk Lite (Raspberry Pi Zero)
Turn a Raspberry Pi Zero W into a wall display that automatically shows your IAmResponding dashboard: no keyboard, no mouse, no logging in by hand.

You set it up once by copying and pasting a single command. After that, the Pi starts the dashboard by itself every time it's turned on, signs in for you, and keeps itself up to date.

## Which version do I need?
This page is the **lite version**, which lives on its own branch, `rpi0`. It is kept separate from the main version on purpose and is never merged into it.

| Your Raspberry Pi | Use |
|---|---|
| **Pi Zero** or **Pi Zero W** | This page, the lite version |
| **Pi 3B+**, **Pi 4** or **Pi 5** | The [main version](https://github.com/CtrlAltJesse/IAmRespondingKiosk/tree/master). It's faster, and the setup is almost the same. |

Why two versions? A Pi Zero has too little memory and too slow a processor for the Chrome-based browser the main version uses. The lite version uses a smaller browser called **Cog** instead. It shows the same dashboard, just more slowly.

*Bookmark this page: [github.com/CtrlAltJesse/IAmRespondingKiosk/tree/rpi0](https://github.com/CtrlAltJesse/IAmRespondingKiosk/tree/rpi0). GitHub opens the main version by default, so if you land there, pick **rpi0** from the branch menu at the top left to come back here.*

## Section 0 - What You Need
- **A Raspberry Pi Zero W.** A plain Pi Zero (no "W") has no Wi-Fi, so it also needs a micro-USB network adapter.
- **A good micro-USB power supply: 5 V, at least 2 A.** A weak phone charger is the #1 cause of a slow or freezing dashboard.
- **A microSD card**, 16 GB or larger.
- **A mini-HDMI to HDMI cable** (or a mini-HDMI adapter) and a TV or monitor.
- **Wi-Fi.** The Pi Zero has no network socket.
- **Another computer** (Windows or Mac) with an SD card slot or a USB SD card reader.
- **Your IAmResponding login** for the dashboard: the **Agency Login Name**, **Username** and **Password**, exactly as you type them on the IAmResponding login page.

## Section 1 - Put Raspberry Pi OS on the SD card
1. On your other computer, download and install **Raspberry Pi Imager** from https://www.raspberrypi.com/software/
2. Put the microSD card in your computer and open Raspberry Pi Imager.
3. For **Device**, pick **Raspberry Pi Zero**.
4. For **Operating System**, click **Raspberry Pi OS (other)**, then pick **Raspberry Pi OS Lite (32-bit)**.
   - It **must** say **Lite**. Lite has no desktop, which is exactly what we want.
   - It must be the current version, based on Debian 13 "Trixie". The older "Bookworm" version doesn't work with the lite version.
5. For **Storage**, pick your microSD card. Double-check it's the card and not another drive!
6. Click **Next**. When asked if you'd like to customise the settings, choose **Edit Settings** (or **Yes**) and fill in:
   - **Hostname:** `iar-kiosk`. This is the name you'll use to find the Pi on your network.
   - **Username and password:** pick your own, and write them down. **Do not use `kiosk` as the username**, because the installer creates its own account with that name.
   - **Wi-Fi:** your network name and password. The Pi Zero W only works with 2.4 GHz Wi-Fi.
   - **Time zone:** your local time zone. This matters: the nightly restart and weekly reboot run on this clock.
   - Under **Services** (or **Remote access**), turn on **SSH** and choose **Use password authentication**.
7. Click **Save**, then **Yes** to write the card. This takes a few minutes. When it's done, take the card out.

## Section 2 - Start the Pi and connect to it
1. Put the microSD card in the Pi and connect the HDMI cable. Plug in the power last: on a Pi Zero, power goes into the micro-USB port marked **PWR**.
2. Wait about **5 minutes**. The first start-up takes a while on a Pi Zero. You'll end up with a text screen that says `iar-kiosk login:`. That's normal.
3. Connect to the Pi from your other computer:
   - **Windows:** click Start, type `PowerShell`, and open it.
   - **Mac:** open **Terminal** (press Cmd + Space, type `Terminal`, press Enter).

   Then type this, replacing `yourname` with the username you picked in Section 1, and press Enter:

       ssh yourname@iar-kiosk.local

   Type `yes` if it asks whether you want to continue connecting, then enter your password. *Nothing shows on screen while you type a password. That's normal; just type it and press Enter.*

*No luck connecting? Plug a USB keyboard into the Pi instead (into the micro-USB port marked **USB**, with an adapter), log in at the `iar-kiosk login:` prompt with the same username and password, and type the command in Section 3 by hand.*

## Section 3 - Run the installer
Copy and paste this whole line, then press Enter:

    sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/CtrlAltJesse/IAmRespondingKiosk/rpi0/install.sh)"

*Check that it says `rpi0` in the middle. The command on the main version's page installs the main version, which won't run on a Pi Zero.*

- If it asks for a password, it wants **your Pi password** from Section 1.
- When it asks for an **Agency login name**, **Username** and **Password**, enter your **IAmResponding** login. Capital letters matter, so type them exactly as on the IAmResponding login page. Again, the password won't show while you type.

The installer downloads everything it needs and sets the Pi up. A Pi Zero is slow, so this can take **an hour or more**. Leave it running, and keep your other computer awake so the connection doesn't drop. You may see a warning that SSH allows password logins. That's expected with the settings above, and you can ignore it. When it finishes, it shows a summary and asks:

    Reboot now to apply the changes and start the kiosk? [y/N]

Type `y` and press Enter.

## Section 4 - You're done!
After a few minutes, the Pi starts straight into your IAmResponding dashboard, accepts the cookie banner, and signs in on its own. A Pi Zero takes a while to load the dashboard every time it starts. That's normal.

From now on it looks after itself:
- **Every night at 3:00 AM** it restarts the browser so it stays fresh.
- **Every Tuesday at 2:00 AM** it reboots.
- **Every night** it installs updates, both for the Pi's software and for this lite version. Updates only ever come from the lite version, so your Pi Zero never switches itself to the main version.
- If the internet drops out, it reloads the dashboard once the connection comes back.

You can unplug the keyboard. You won't need it again.

## Section 5 - Making changes later
For all of these, first connect to the Pi as in Section 2 (`ssh yourname@iar-kiosk.local`).

### Changed your IAmResponding login?
Copy and paste this whole line, then press Enter:

    sudo sed -i '/^IAR_AGENCY=/d;/^IAR_USER=/d;/^IAR_PASS=/d' /etc/iar-kiosk/kiosk.conf && sudo /opt/iar-kiosk/install.sh --skip-clone

It asks for your IAmResponding **Agency login name**, **Username** and **Password** again, saves them, and restarts the dashboard. Any symbols in your password are fine.

### Want to show a different dashboard address?
Open the settings file:

    sudo nano /etc/iar-kiosk/kiosk.conf

Change the address on the `KIOSK_URL=` line. To exit nano press [Ctrl]+[X], then [Y] to save, then [Enter]. Then apply your change:

    sudo systemctl restart iar-kiosk

### Update right now instead of waiting for tonight

    sudo systemctl start iar-kiosk-update

### Remove the kiosk completely

    sudo /opt/iar-kiosk/install.sh --uninstall

This removes the kiosk and your stored IAmResponding login from the Pi.

### Moving to a faster Pi later?
Set up the new Pi from scratch with the [main version](https://github.com/CtrlAltJesse/IAmRespondingKiosk/tree/master), using its own instructions. A Pi Zero can't be switched over, and there's nothing to copy across except your IAmResponding login.

## Troubleshooting
**The screen is black, or says "No signal".**
Wait five minutes after turning it on. The Pi only checks for a screen when it starts, so make sure the TV is on and the HDMI cable is plugged in, then restart the Pi: connect (Section 2) and type `sudo reboot`, or unplug the power and plug it back in. Still black? Try a different HDMI cable or adapter. Some TVs need a fixed screen size; see `RESOLUTION` in the [technical reference](docs/reference.md).

**It's stuck on the login page.**
The Pi only tries to sign in twice, so a wrong password can't lock your account. Check your agency, username and password (capital letters matter) in the settings file (Section 5), then restart it with `sudo systemctl restart iar-kiosk`.

**The dashboard is slow or freezes.**
Some slowness is normal on a Pi Zero. Connect (Section 2) and type `vcgencmd get_throttled`. If it shows anything other than `throttled=0x0`, the Pi is short on power or too hot: use a proper 5 V 2 A power supply. A lower screen resolution also helps: see `RESOLUTION` in the [technical reference](docs/reference.md). If it's still too slow for your needs, a Raspberry Pi 3B+ with the [main version](https://github.com/CtrlAltJesse/IAmRespondingKiosk/tree/master) is much faster.

**I need a text screen on the Pi itself.**
Plug in a keyboard (with a micro-USB adapter) and press [Ctrl]+[Alt]+[F2]. Log in with your Pi username and password. Press [Ctrl]+[Alt]+[F1] to go back to the dashboard.

**Asking for help?**
Say that you're using the **lite version (rpi0)**. These two commands show what the kiosk has been doing. Copy their output into your question:

    journalctl -t iar-kiosk -b --no-pager | tail -50
    journalctl -u iar-kiosk-healthcheck -n 20 --no-pager

## More details
Settings, installer options and how the lite version works are in the [technical reference](docs/reference.md).

*Looking for the old manual guide (nodm, Tampermonkey, etc.)? It's in [docs/legacy](docs/legacy/README.md).*
