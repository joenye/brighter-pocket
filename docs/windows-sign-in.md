# What to know before signing in

The companion for Windows signs in to Apple to put Pocket on your iPhone or iPad.

- **It is not Apple's own way.** The companion signs in as Xcode does, through
  [isideload](https://github.com/nab138/isideload), the library sideloading tools use. Apple
  doesn't support it for other apps, has blocked it several times since October 2026, and could
  act on an account that uses it. If that worries you, use an Apple Account made for this.
- **Your password** goes only to Apple: the sign-in proves you know it without sending it. It is
  not kept, so each renewal asks again.
- **The anisette server.** Apple asks every sign-in for data naming the device it comes from, which
  a PC can't make. It comes from a server run by isideload's author (`ani.iloader.app`), and the
  sign-in describes itself to Apple as a Mac's. The server sees your internet address and that a
  sign-in happens, never your account or password. **Advanced** on the sign-in page takes another
  server's address, such as your own.
- **When Apple refuses:** in December 2026 Apple turned away about half of all first sign-ins made
  this way, whatever the account ("possible environment mismatch"), and its server was often busy. The
  companion tries again by itself, with a new device identity where that is what helps, for up to a
  minute, and never sends your password's proof more than twice. If it still fails, wait a few
  minutes. For other refusals, choose **Start Fresh** under **Advanced** and sign in again.
