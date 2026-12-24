# Live watch data

FitVault can show your heart rate in the menu bar while your watch broadcasts it over Bluetooth. Readings stay on your Mac and are not saved.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/watch-dark.png">
    <img src="images/watch-light.png" width="396" alt="The FitVault menu with live heart rate, stress, Body Battery and steps from a paired watch">
  </picture>
</p>

## Heart rate

1. Turn on **Connect to my watch** in Settings > Watch.
2. Start **Broadcast Heart Rate** on your watch. On most Garmin watches it's under Sensors & Accessories > Wrist Heart Rate.
3. Pick your watch in the list.

After that, FitVault connects on its own whenever the watch broadcasts. Your watch stays connected to your phone. The broadcast runs until you press STOP and uses more battery.

Other Bluetooth heart rate sensors work too.

## Pairing a Garmin watch

With **Pair this Mac with the watch** in Settings > Watch, you also get stress, Body Battery, respiration, steps, calories and floors. macOS shows a pairing code the first time: check that it matches the one on the watch and accept it on both.

When the pairing and the broadcast are both available, FitVault uses the pairing. If the pairing goes silent, it falls back to the broadcast. **Readings come from** in Settings > Watch shows which one is in use.

To undo the pairing, turn the setting off and remove the watch in System Settings > Bluetooth.

This uses Garmin's private Bluetooth protocol, so a watch update could break it. I tested it with a Descent G1 Solar.

## Who gets the watch

Without the broadcast, the watch talks to one device at a time: your phone or your Mac. Whoever connects first keeps it.

- While the watch broadcasts, everything is live, even with your phone connected.
- While your phone is connected and the watch isn't broadcasting, there is nothing to read. FitVault waits.
- While your phone isn't connected, FitVault reads the watch without the broadcast. You choose how.

## Check in or stay connected

Under **When your phone isn't connected** in Settings > Watch, you choose what FitVault does with the free connection.

**Check in now and then** connects for about a second, reads the watch and lets go. Choose it if your phone is usually with you. **Refresh** sets how often, from every 15 seconds to every 15 minutes. A longer delay leaves the watch free more of the time. The heart in the menu bar is outlined in this mode.

**Stay connected** keeps the connection, so everything is live. Choose it if your phone is often away or off. The watch gets no calls, messages or syncs from your phone while your Mac holds it, and it uses more battery.

Your phone can't ask for its turn while your Mac holds the watch, even when it's right next to it. That's why FitVault lets go for 30 seconds every 5 minutes. If your phone is near, it connects and keeps the watch, and FitVault comes back once your phone is out of reach. If not, FitVault reconnects.

You can change this under **Let your phone connect**. A shorter time gets your phone back sooner, a longer one means fewer gaps in your readings. With **Never**, your phone can't connect while FitVault runs.

FitVault also lets go of the watch when your Mac goes to sleep.
