# Help with Cadence

## Try it without a server

Get [Cadence for Navidrome](https://apps.apple.com/app/id6840114108) from the App Store, open it and choose
**Try the demo**. It has made-up music, so you can look around, play songs, start a radio and download
without signing in anywhere.

## Connect your own music

Cadence plays the music on a server you run yourself:

- **[Navidrome](https://www.navidrome.org)** alone gives you your library, playlists and likes.
- **The Cadence server** beside it adds mixes, radio, new music and lyrics. The
  [setup guide](docs/SETUP.md) takes you through it.

On the sign-in screen, enter the server's address with the user name and password you use in Navidrome.

For a server on your home network:

- Type the whole address with `http://` and the port, for example `http://192.168.1.50:4533`.
- Use the number (IP address) or a name that ends in `.local`. iPhones don't allow plain `http` to names
  like `navidrome.lan`.
- If you copy the address from a browser, leave out `/app` and everything after it.
- The iPhone asks whether Cadence may use your local network. Choose **Allow**, then tap **Sign in** again.

## When something doesn't work

| What you see | What to try |
| --- | --- |
| "No connection" although Wi-Fi works | On the iPhone, open Settings, Privacy & Security, Local Network, and turn Cadence on. Then sign in again. |
| "The server's certificate could not be verified" | For a server at home without a certificate, start the address with `http://`. |
| Can't connect | Open the address in your phone's browser. Outside your home it needs `https`. |
| Wrong username or password | Use your Navidrome sign-in, not an email address. |
| No mixes or Discover | You're connected to Navidrome alone. Use the address of the Cadence server. |
| "Nothing by this artist" | With Navidrome alone, this happens when the song names a guest too. Look the artist up in Library, Artists. |
| Even volume changes nothing | It needs the Cadence server. |
| A song won't start | Check that it plays in Navidrome. Songs marked New come from the server's music source. |

More answers are in the [troubleshooting part of the setup guide](docs/SETUP.md#8-troubleshooting).

## Ask or report a problem

- [Open an issue](https://github.com/JhinxDev/cadence/issues) on GitHub. Say which app and version you use
  (Settings, About) and what happened. Leave out passwords and private addresses.
- Or write through [jhinx.dev/contact](https://jhinx.dev/contact).

What the apps store and send is in the [privacy policy](PRIVACY.md).
