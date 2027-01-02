# Privacy

This covers the Cadence apps for iPhone and Windows, and the Cadence server you host yourself.
Last changed on January 2, 2027.

**In short: Cadence has no accounts of its own, no ads, no analytics and no tracking. The people who
make Cadence receive no data from the apps or from your server.**

## The iPhone app

- **It talks to the server you sign in to.** That is your own Cadence or Navidrome server, or one that
  someone you know runs. Your user name, your searches, what you play and what you like go there, and
  only there.
- **Your sign-in is kept in the iPhone's keychain.** Signing out removes it. iOS can keep it after you
  delete the app, so sign out first if you want it gone.
- **When you connect straight to Navidrome, saved cover addresses contain a sign-in code** made from your
  password, as the Subsonic API asks for. They are kept in the app's own files on the iPhone, can be part
  of an iPhone backup, and stay with your downloads until you remove those. The code stops working when
  you change your password.
- **Downloads, covers, your queue and your settings are kept on the iPhone.** Deleting the app deletes them.
- **With a Cadence server, your queue and your place in it are also kept on that server,** with the name of
  the device, so that you can continue on another one.
- **Some covers come from a public music catalog.** When your server suggests a song you don't have yet,
  the app loads its cover from the picture address your server gives it, usually Deezer's. As with any
  picture on the web, that company sees the request and the IP address it came from.
- **The demo stays on the iPhone.** It uses made-up music and connects to nothing.
- **It asks for access to your local network** only to reach a server on your home network.

The app does not ask for your location, contacts, photos, microphone or advertising identifier, and it
contains no code from advertising or analytics companies.

## The Windows app

The same applies to the Windows app. It also asks GitHub for the newest version of Cadence, so that it
can tell you about an update.

## Your server

Whoever runs the server controls what is on it: user names, playlists, likes and the listening history
that mixes and radio are built from. That person decides how long it is kept and who can sign in, and is
the one to ask when you want something corrected or deleted.

To suggest music and show lyrics, the Cadence server asks a music catalog (Deezer) about artists and
songs, and LRCLIB about lyrics. Those questions contain names of artists, songs and albums, and what is
typed into the search. They do not contain your user name. The person who runs the server can add other music sources, which have their own
rules.

## Children

Cadence is made for a general audience and collects no data from anyone, children included.

## Changes and questions

Changes to this page appear in its [history](https://github.com/JhinxDev/cadence/commits/main/PRIVACY.md).
Ask questions in the [issues](https://github.com/JhinxDev/cadence/issues) or through
[jhinx.dev/contact](https://jhinx.dev/contact).
