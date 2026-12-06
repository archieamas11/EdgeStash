<p align="center">
  <img src="Design/AppIcon.png" width="112" height="112" alt="EdgeStash app icon">
</p>

<h1 align="center">EdgeStash</h1>

<p align="center">A macOS menu bar app that tucks windows against your screen edges until you need them again.</p>

## See it in action

![Animated walkthrough of stashing, revealing, and restoring a window with Slide and Expand & Shrink](Design/Showcase/demo.gif)

[Watch the 16-second video (MP4)](Design/Showcase/demo.mp4)

### Screenshots

| Shortcuts | Appearance |
| --- | --- |
| [![EdgeStash shortcut settings](Design/Showcase/shortcuts.png)](Design/Showcase/shortcuts.png) | [![EdgeStash appearance settings with an indicator preview](Design/Showcase/appearance.png)](Design/Showcase/appearance.png) |

## Build from source

Requires macOS 13 or later and Xcode Command Line Tools.

```sh
git clone https://github.com/archieamas11/EdgeStash.git
cd EdgeStash
sh scripts/build-app.sh
```

Move `dist/EdgeStash.app` to Applications and open it. From the menu bar, choose **Enable Accessibility…** and allow EdgeStash to move windows.

## Use

1. Focus a window and press **Control + Option + Command + an arrow key** to stash it on that edge.
2. Hover over or click its edge tab to show the window again.
3. Press the same shortcut with the window focused to return it to its original position. To restore every stashed window, choose **Restore All Windows** from the menu bar.

Open **Settings…** from the menu bar to change shortcuts, appearance, and when windows hide. On macOS 14 or later, enable **Screen Recording** in Stash settings for additional animations.

## License

The EdgeStash source code, original artwork, and demo are available under the [MIT License](LICENSE). Screenshots include Apple’s macOS interface elements.
