# IAmRespondingKiosk
Turn a Raspberry Pi into a wall display that automatically shows your IAmResponding dashboard: no keyboard, no mouse, no logging in by hand.

You set it up once by copying and pasting a single command. After that, the Pi starts the dashboard by itself every time it's turned on, signs in for you, and keeps itself up to date.

*Looking for the old manual guide (nodm, Tampermonkey, etc.)? It's in [docs/legacy](docs/legacy/README.md).*

## Section 0 - What You Need
- **A Raspberry Pi 3B+** (a Pi 4 or 5 also works great).
- **A good power supply: 5 V, at least 2.5 A.** A weak phone charger is the #1 cause of a slow or freezing dashboard.
- **A heatsink** for the Pi. They cost a few dollars and stop it slowing down when it gets warm.
- **A microSD card**, 16 GB or larger.
- **An HDMI cable** and a TV or monitor.
- **An internet connection.** A network cable is more reliable than Wi-Fi, but Wi-Fi works.
- **Another computer** (Windows or Mac) with an SD card slot or a USB SD card reader.
- **Your IAmResponding login** for the dashboard: the **Agency Login Name**, **Username** and **Password**, exactly as you type them on the IAmResponding login page.

## Section 1 - Put Raspberry Pi OS on the SD card
1. On your other computer, download and install **Raspberry Pi Imager** from https://www.raspberrypi.com/software/
2. Put the microSD card in your computer and open Raspberry Pi Imager.
3. For **Device**, pick **Raspberry Pi 3** (or whichever Pi you have).
4. For **Operating System**, click **Raspberry Pi OS (other)**, then pick **Raspberry Pi OS Lite (64-bit)**.
   - It **must** say **Lite**. Lite has no desktop, which is exactly what we want.
   - The current version (based on Debian 13 "Trixie") is recommended. The older "Bookworm" version also works.
5. For **Storage**, pick your microSD card. Double-check it's the card and not another drive!
6. Click **Next**. When asked if you'd like to customise the settings, choose **Edit Settings** (or **Yes**) and fill in:
   - **Hostname:** `iar-kiosk`. This is the name you'll use to find the Pi on your network.
   - **Username and password:** pick your own, and write them down. **Do not use `kiosk` as the username**, because the installer creates its own account with that name.
   - **Wi-Fi:** your network name and password. Skip this if you're using a network cable.
   - **Time zone:** your local time zone. This matters: the nightly restart and weekly reboot run on this clock.
   - Under **Services** (or **Remote access**), turn on **SSH** and choose **Use password authentication**.
7. Click **Save**, then **Yes** to write the card. This takes a few minutes. When it's done, take the card out.

## Section 2 - Start the Pi and connect to it
1. Put the microSD card in the Pi, connect the HDMI cable and network cable (if using one), and plug in the power last.
2. Wait about **3 minutes**. The first start-up takes a little longer. You'll end up with a text screen that says `iar-kiosk login:`. That's normal.
3. Connect to the Pi from your other computer:
   - **Windows:** click Start, type `PowerShell`, and open it.
   - **Mac:** open **Terminal** (press Cmd + Space, type `Terminal`, press Enter).

   Then type this, replacing `yourname` with the username you picked in Section 1, and press Enter:

       ssh yourname@iar-kiosk.local

   Type `yes` if it asks whether you want to continue connecting, then enter your password. *Nothing shows on screen while you type a password. That's normal; just type it and press Enter.*

*No luck connecting? Plug a USB keyboard into the Pi instead, log in at the `iar-kiosk login:` prompt with the same username and password, and type the command in Section 3 by hand.*

## Section 3 - Run the installer
Copy and paste this whole line, then press Enter:

    sudo bash -c "$(curl -fsSL https://raw.githubusercontent.com/CtrlAltJesse/IAmRespondingKiosk/master/install.sh)"

- If it asks for a password, it wants **your Pi password** from Section 1.
- When it asks for an **Agency login name**, **Username** and **Password**, enter your **IAmResponding** login. Capital letters matter, so type them exactly as on the IAmResponding login page. Again, the password won't show while you type.

The installer downloads everything it needs and sets the Pi up. This takes **10–20 minutes** on a Pi 3B+. You may see a warning that SSH allows password logins. That's expected with the settings above, and you can ignore it. When it finishes, it shows a summary and asks:

    Reboot now to apply the changes and start the kiosk? [y/N]

Type `y` and press Enter.

## Section 4 - You're done!
After about a minute, the Pi starts straight into your IAmResponding dashboard, accepts the cookie banner, and signs in on its own.

From now on it looks after itself:
- **Every night at 3:00 AM** it restarts the browser so it stays fresh.
- **Every Tuesday at 2:00 AM** it reboots.
- **Every night** it installs updates, both for this tool and for the Pi's software.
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

## Troubleshooting
**The screen is black, or says "No signal".**
Wait two minutes after turning it on. The Pi only checks for a screen when it starts, so make sure the TV is on and the HDMI cable is plugged in, then restart the Pi: connect (Section 2) and type `sudo reboot`, or unplug the power and plug it back in. Still black? Try a different HDMI port or cable. Some TVs need a fixed screen size; see `RESOLUTION` in the [technical reference](docs/reference.md).

**It's stuck on the login page.**
The Pi only tries to sign in twice, so a wrong password can't lock your account. Check your agency, username and password (capital letters matter) in the settings file (Section 5), then restart it with `sudo systemctl restart iar-kiosk`.

**The dashboard is slow or freezes.**
Connect (Section 2) and type `vcgencmd get_throttled`. If it shows anything other than `throttled=0x0`, the Pi is short on power or too hot: use a proper 5 V 2.5 A power supply and add a heatsink.

**I need a text screen on the Pi itself.**
Plug in a keyboard and press [Ctrl]+[Alt]+[F2]. Log in with your Pi username and password. Press [Ctrl]+[Alt]+[F1] to go back to the dashboard.

**Asking for help?**
These two commands show what the kiosk has been doing. Copy their output into your question:

    journalctl -t iar-kiosk -b --no-pager | tail -50
    journalctl -u iar-kiosk-healthcheck -n 20 --no-pager

## More details
Settings, installer options and how it all works are in the [technical reference](docs/reference.md).

## Final Note
This rewrite was completed completely using Claude Code as a challenge to learn this technology further.
