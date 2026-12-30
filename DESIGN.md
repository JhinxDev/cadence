# Cadence design

How the iPhone app and the Windows app look and behave. Both follow this file, and a change to a color, a size or a screen starts here.

## Direction

A dark, quiet room where the album covers bring the color. The interface itself stays neutral with a slight violet undertone, and one deep purple marks what is active or what to press. It is a music player people use every day, so familiar controls in familiar places win over original ones.

- Covers, titles and artists are the content. Decoration that carries no meaning is left out.
- Plenty of information in reach: rows are compact, and the next useful action is one tap or one right-click away.
- Plain words. A button names what it does, an error says what happened and what to do.

## Color

| Token | Value | Use |
| --- | --- | --- |
| `canvas` | `#0B0A10` | Page background |
| `surface` | `#15131D` | Panels, sidebars, sheets, cards |
| `surfaceRaised` | `#1F1C2A` | Hover, selected rows, menus, inputs |
| `stroke` | `#FFFFFF` at 8% | Hairlines between areas. Never a border around a card inside another card |
| `ink` | `#F5F3FA` | Titles, primary icons |
| `inkSecondary` | `#B5B0C4` | Artists, descriptions, metadata |
| `inkMuted` | `#918CA3` | Times, counts, inactive tabs. The faintest text allowed (5.8:1 on `canvas`) |
| `accent` | `#7C3AED` | Filled buttons with white text, slider fill, active switch |
| `accentHover` | `#8B4DF5` | Hover and pressed state of `accent` |
| `accentInk` | `#B8A1FF` | Accent as text or icon on dark: active tab, liked heart, playing row, links |
| `success` | `#4ADE9A` | Saved, downloaded |
| `danger` | `#FF6B81` | Delete, errors |

The purple appears on the main action, the current selection, the playing song and progress. It is not used for decoration. Behind Home, a mix, an album and Now Playing there may be one soft wash of the cover's own color. Moods have no colors of their own.

The app icon is a purple ring open to the right, so it reads as a "C", around a white play button on a dark purple tile. `docs/images/app-icon.svg` is the drawing every size comes from. Nothing else goes on it: no glow, no metal, no text.

## Type

iPhone uses SF Pro through the system text styles, so Dynamic Type works everywhere. Windows uses Inter with `font-variant-numeric: tabular-nums` for every number. Monospace fonts are not used for interface text, times or numbers.

| Role | iPhone | Windows |
| --- | --- | --- |
| Screen title | `.largeTitle` bold | 28px, 700, -0.02em |
| Section title | `.title2` bold | 20px, 700, -0.01em |
| Song title | `.body` | 14px, 500 |
| Artist, details | `.subheadline` | 13px, 400 |
| Smallest text (times, counts, tags) | `.caption`, never below 12pt | 12px |

Section titles stand alone. There are no small capital labels above them. Titles use sentence case.

## Shape and space

- Spacing steps: 4, 8, 12, 16, 24, 32. More space above a section title than below it.
- Corners: covers 6 (rows), 10 (cards), 14 (large). Sheets and panels 14 to 16. Artists are round. Pills only for small filters and tags.
- One way to lift something off the page: either a hairline or a shadow, not both.
- Tap targets are at least 44pt on iPhone and 32px on Windows.

## Motion

150 to 250 ms with a strong ease-out, only to show a change of state. Pressing something scales it slightly right away. Lists and pages do not animate in. With Reduce Motion, movement becomes a short fade.

## Words

The same thing has the same name on every device.

| Name | Meaning |
| --- | --- |
| Mix | A list Cadence made. It stays the same all day. **New version** makes another one |
| Radio | Endless music from a song, an artist or a mood |
| Familiar, Balanced, New | How much of a mix or radio the listener already knows. The only control for it |
| Save | Put a discovery song into the library |
| Like | The heart |
| Worth saving | New songs the listener finished at least twice or liked. Nothing is saved on its own |
| Don't play again | Hide a song or an artist from everything Cadence suggests |
| New | Small tag on songs that are not in the library |

Leave out: vibe, flow, blend, tune, dial, pulse, companion, percent matches, and invented numbers.

## Places

Both apps have the same four places plus Stats and Settings.

1. **Home** is the listener's own music: mood filter (All, Chill, Energize, Discover), *Continue from another device* when there is one, New music for you (the playlists of songs they don't own, when the server makes them), Shortcuts (the speed dial), Quick picks, Made for you, Worth saving, Listen again, Recently added.
2. **Discover** is everything new to them: Discover Mix, New music for you, New releases, Artists you might like, radio by mood.
3. **Library** has Playlists, Albums, Artists, Songs and Downloads (iPhone), each complete, sortable and searchable. Playlists start with the one that changed last. Liked shows liked albums with See all, then liked songs with Play, Shuffle and Download, the latest like first.
4. **Search** covers the library and the catalog at once. Before typing it shows recent searches, suggestions, moods and genres.

Against a plain Navidrome server Discover is hidden, Home shows library shelves, and nothing offers an action that server cannot do.

An artist's page has Play, Shuffle and Radio over all of their songs, then the first of them with a way to the whole list (five on the iPhone, ten on Windows), releases and related artists. The most popular song comes first. An album has a heart next to Play and Like in its menu. A mix says how often it changes.

Every song has the same menu, in this order: Play next, Add to queue, Start radio, Add to playlist, Go to album, Go to artist, Save or Download, Don't play again, Delete from library. Actions that don't apply are left out. The heart is always outside the menu.

Shared states: covers and rows load as still placeholders in their final size. Empty places say what will appear and offer the action that fills them. A problem keeps the old content on screen with one line above it and a way to retry.

## iPhone

- Four tabs: Home, Discover, Library, Search. The mini player sits above them, the iOS 26 accessory where available. System navigation bars with large titles, system back gestures, system sheets, menus and swipe actions.
- Liquid Glass only on controls that float: tab bar, mini player, player buttons. Content stays on solid surfaces.
- Song row: cover 48, title, artist, the New tag or download mark, and a menu button. Swipe right to play next, swipe left to add to the queue. Tapping plays the list from that song. Long press opens the same menu.
- Now Playing: large cover, title and artist (both open their pages), heart, menu, scrubber, shuffle, previous, play, next, repeat, then Lyrics, AirPlay, sleep timer and Queue.
- Queue: the current song, what comes next with drag to reorder and swipe to remove, Clear, and Undo. A radio shows Familiar, Balanced, New.
- Lyrics scroll with the song, and tapping a line jumps there.
- CarPlay: Home, Discover, Library, and the radio modes. Liked holds albums and songs, and an artist has Play all, Shuffle and Radio. Lists stay short, updates happen in place, and Up Next always plays the entry that was tapped.

## Windows

- Left sidebar (232px): places, then the playlists. Below 900px it shrinks to icons. The page uses the whole width that is left, with no maximum.
- Player along the bottom. Queue, lyrics and song details open in one panel on the right that pushes the page instead of covering it. Below 1100px it lies over the page, and on tall, narrow windows it may dock below the page.
- Song lists are tables with 44px rows: number or cover, title and artist, album, plays, added, length. Extra columns disappear as space gets smaller. Heart and menu button appear on hover, focus and on the playing row. Long lists are virtualised.
- Cards grow to fill the row (`auto-fill`, at least 160px). The play button on a cover plays, the rest of the card opens the page.
- Right-click opens the song menu everywhere, and it is never cut off by another panel.
- Space plays and pauses, Ctrl+K searches, Ctrl+Left and Ctrl+Right change songs, Ctrl+Up and Ctrl+Down change the volume, L likes, Q opens the queue, Esc closes what is open. The Settings page lists them.
- Full screen Now Playing with the cover and lyrics.
- Text selection, focus rings, scrollbars and sliders use the colors above.

## Performance

- The last known Home, library lists and covers appear at once on start, then refresh quietly. A page that was open before does the same.
- Playback progress updates only the views that show it.
- Lists ask for covers in the size they show, and decoded images are limited by memory, not by count.

## License

MIT, like the rest of Cadence. Icons are SF Symbols on iPhone and Lucide (ISC) on Windows.
