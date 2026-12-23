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

- While the watch broadcasts, everything is live.
- While your phone isn't connected to the watch, FitVault reads it every 30 seconds without the broadcast. The heart in the menu bar is outlined then.
- While your phone is connected and the watch isn't broadcasting, there is nothing to read.

To undo it, turn the setting off and remove the watch in System Settings > Bluetooth.

This uses Garmin's private Bluetooth protocol, so a watch update could break it. I tested it with a Descent G1 Solar.
