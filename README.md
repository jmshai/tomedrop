# TomeDrop

**Sync ebooks from your Mac to Apple Books and your Android e-reader, over your own Wi-Fi.**

TomeDrop is a small, free Mac app for people who read on both Apple devices and an e-ink reader. Download an EPUB, fix its cover if you want to, and press Sync. The book is added to Apple Books, which delivers it to your iPhone and iPad through iCloud, and it becomes available to your Boox, Hisense, Meebook or other Android e-reader through a private catalog on your home network.

If you have been looking for a way to use your Apple Books library on an Android e-reader, or for a lightweight Calibre alternative on macOS, this is what TomeDrop is for.

![Demo: TomeDrop picks up a downloaded EPUB, changes its cover, syncs it to Apple Books and shares it with an e-reader](docs/demo.gif)

*Shown with public-domain books. The e-reader screen is an illustration.*

**[Download TomeDrop for Mac](https://github.com/jmshai/tomedrop/releases/latest/download/TomeDrop.dmg)** (macOS 13 or later, Apple silicon and Intel, under 1 MB)

## Contents

- [Features](#features)
- [Install](#install)
- [Allow TomeDrop in System Settings](#allow-tomedrop-in-system-settings)
- [First use](#first-use)
- [Connect your e-reader](#connect-your-e-reader)
- [Everyday use](#everyday-use)
- [Frequently asked questions](#frequently-asked-questions)
- [Troubleshooting](#troubleshooting)
- [Privacy and security](#privacy-and-security)
- [Uninstall](#uninstall)
- [Build from source](#build-from-source)
- [License](#license)

## Features

- **Watches your Downloads folder.** New EPUB files appear in TomeDrop by themselves. PDFs are optional.
- **Nothing syncs until you say so.** New books are marked Not Synced, so you can check them first. Automatic syncing is available in Settings.
- **Change EPUB covers.** Choose an image or drag one onto a book. The cover is saved inside the EPUB file, so it travels with the book.
- **Works with your existing Apple Books library.** DRM-free books already in Apple Books are shared with your e-reader too.
- **Sync or remove in bulk.** Select several books and remove them from TomeDrop, from Apple Books, or from both. Removed files go to the Trash.
- **OPDS catalog.** Works with reading apps that support OPDS, and has a plain download page for e-readers that only have a browser.
- **No account and no TomeDrop cloud.** Books go directly from your Mac to your e-reader.

![TomeDrop library on macOS showing synced and unsynced EPUB books](docs/library.png)

![Selecting several books in TomeDrop to sync or remove them together](docs/select.png)

## Install

1. Download [TomeDrop.dmg](https://github.com/jmshai/tomedrop/releases/latest/download/TomeDrop.dmg).
2. Open the file and drag **TomeDrop** onto the **Applications** folder.
3. Open **TomeDrop** from Applications.

macOS will block it the first time. The next section explains why and how to allow it.

## Allow TomeDrop in System Settings

TomeDrop is not signed with a paid Apple Developer certificate, so macOS cannot verify who made it and shows a warning such as "TomeDrop Not Opened". You only need to allow it once per version:

1. Open TomeDrop and, when the warning appears, click **Done**. Do not click Move to Trash.
2. Open **System Settings** and go to **Privacy & Security**.
3. Scroll down to **Security**. Next to the message about TomeDrop, click **Open Anyway**.
4. Click **Open Anyway** again and enter your Mac password or use Touch ID.

The **Open Anyway** button only appears for about an hour after you try to open the app. If it is missing, open TomeDrop again and go back to Privacy & Security.

Only do this for apps you trust. If you prefer, read the code in this repository and [build TomeDrop yourself](#build-from-source).

### Permissions macOS may ask for

| Request | Why TomeDrop needs it |
|---|---|
| Downloads folder | To notice new books |
| Data from other apps, or iCloud Drive | To read your Apple Books library |
| Local network or incoming connections | To let your e-reader download books |

If you clicked Don't Allow by mistake, you can change it in **System Settings > Privacy & Security**, under **Files & Folders** or **Local Network**. For incoming connections, look in **System Settings > Network > Firewall > Options**.

## First use

1. **Open TomeDrop.** If you use Apple Books, your existing books appear in the Library. Books already in Downloads are left alone; only new arrivals are imported. Use **Add Books** or drag files in to add older ones.
2. **Decide about Apple Books.** It is on by default. If you only use an e-reader, turn off **Use Apple Books** in **Devices**.
3. **For iPhone and iPad,** check that iCloud is on for Books on every device: System Settings (or Settings) > your name > iCloud, then turn on Books and iCloud Drive.
4. **Connect your e-reader** using the steps below.
5. **Optional:** click the TomeDrop icon in the menu bar and choose **Open at Login**.

Want something to test with? [Project Gutenberg](https://www.gutenberg.org) has thousands of free, public-domain EPUB books.

## Connect your e-reader

Your Mac and e-reader must be on the same network, and TomeDrop must be running.

### With a reading app (recommended)

1. In TomeDrop, open **Devices** and copy the **Catalog address**.
2. On the e-reader, open a reading app that supports OPDS, such as [KOReader](https://koreader.rocks), [Readest](https://readest.com) or Moon+ Reader.
3. Add a new OPDS catalog in that app and enter the address.
4. Open the catalog and tap a book to download it. Some apps can also download new books from a catalog automatically.

### With a web browser

Open the **Download page** address from **Devices** in the e-reader's browser and tap a book. Nothing needs to be installed.

## Everyday use

1. Download an EPUB. It appears in TomeDrop within about ten seconds, marked **Not Synced**.
2. To change the cover, click the three dots under the book and choose **Change Cover**, or drag an image onto it.
3. Click **Sync**. The book is added to Apple Books and appears in your e-reader's catalog. A small book icon shows that it is in Apple Books.

Closing the window keeps TomeDrop running in the menu bar. To stop it, choose **Quit TomeDrop** there.

### Removing books

| Choice | What happens |
|---|---|
| Remove from Both | TomeDrop's copy and the Apple Books copy go to the Trash |
| TomeDrop Only | The book stays in Apple Books but is no longer shared with your e-reader |
| Apple Books Only | The Apple Books copy goes to the Trash and your e-reader can still download the book |

Books already downloaded to an e-reader stay there until you delete them on the device.

### Reading progress (experimental)

TomeDrop can share your place in a book between Apple Books and [KOReader](https://koreader.rocks) through a KOReader sync server, either your own or a public one.

1. In TomeDrop, open **Settings**, enter the server and an account under **Reading Progress**, and sign in.
2. Use the same server and account in KOReader's **Progress sync** menu.
3. Download the book from TomeDrop's catalog, so both devices have the same file.

Your place in Apple Books is sent automatically while the Mac is awake. When KOReader has a newer place, the book shows it. Choose **Continue in Apple Books** from the book's menu, then turn a page and close the book so your iPhone gets the new place too.

Apple offers no official way to do this. TomeDrop only reads the Apple Books database and never changes it, and an update to Books may pause this feature. Both directions start about half a page before the place you left, as audiobook apps do, so expect to land near it and not on the exact line.

## Frequently asked questions

### How do I sync Apple Books with an Android e-reader?

Apple Books has no Android app, so its library cannot be opened on Android directly. TomeDrop reads the DRM-free EPUB and PDF files in your Apple Books library on the Mac and offers them to your e-reader as an OPDS catalog.

### Which e-readers work?

Any device that can run an OPDS reading app or open a web page and download files from it should work. That includes Android e-readers and e-ink phones from Boox (Onyx), Hisense, Meebook and Bigme, as well as Android phones and tablets. Kobo and PocketBook devices running KOReader can use the catalog too. TomeDrop has not been tested on every model.

### Does it work with Kindle?

Not directly. Kindle devices do not open EPUB files downloaded this way. Amazon's Send to Kindle is a better fit.

### Can I read books I bought from the Apple Books store on my e-reader?

Usually not. Most purchased books are copy-protected and only open in Apple Books. TomeDrop does not remove DRM, and it skips protected files.

### How is it different from Calibre?

Calibre is a complete ebook manager with format conversion, metadata editing and much more. TomeDrop does one job: get EPUBs from your Mac to Apple Books and your e-reader, with the right cover. If you need conversion, use Calibre.

### Does it sync my reading position?

Your place in a book, yes, as an experimental option for KOReader. See [Reading progress](#reading-progress-experimental). Highlights and notes are not synced.

### Does it work away from home?

No. Your e-reader can only download books while it is on the same network as your Mac. Books that are already downloaded work anywhere.

## Troubleshooting

**The e-reader cannot connect.** Check that both devices are on the same Wi-Fi, that TomeDrop is running and that the Mac is awake. Compare the address with the one in **Devices**, because your Mac's address can change. Guest networks and VPNs often block devices from seeing each other.

**A downloaded book does not appear.** Look in **Activity** for the reason. The file must be directly in the watched folder, not in a subfolder, and must be an EPUB. PDFs have to be turned on in **Settings**.

**A book does not reach my iPhone.** Check that it is in Books on the Mac first. If it is, iCloud may need a few minutes, or Books may be turned off in iCloud settings.

**A removed book still shows in Apple Books.** Quit Books with Command-Q and open it again. If it is still there, delete it in Books. Apple does not offer other apps an official way to delete books, so TomeDrop moves the book's file to the Trash instead.

**I changed a cover but Apple Books shows the old one.** Books that were already in Apple Books keep their old copy. Remove the book from **Apple Books Only**, then sync it again.

**Reading progress says TomeDrop does not have permission.** Open **System Settings > Privacy & Security > Files & Folders** and turn on TomeDrop's access to data from other apps. If it is not listed there, add TomeDrop under **Full Disk Access**, which is a broader permission. Then quit TomeDrop from the menu bar and open it again. You may need to repeat this after updating.

## Privacy and security

- TomeDrop has no account, analytics or ads, and does not upload your books. If you turn on reading progress, your positions go to the sync server you choose. iCloud syncing is done by Apple Books.
- The catalog address contains a private key. Anyone on your network who has the full address can download your synced books, so do not share it.
- The connection to your e-reader is not encrypted. Use TomeDrop on a network you trust, not on public Wi-Fi.
- TomeDrop's settings can only be reached from your Mac.

## Uninstall

1. Choose **Quit TomeDrop** from the menu bar, then move the app to the Trash.
2. To remove its settings and its copies of your books, delete `~/Library/Application Support/TomeDrop`.

Your Apple Books library is not affected.

## Build from source

You need a Mac with Apple's Command Line Tools (`xcode-select --install`). There are no other dependencies.

```sh
git clone https://github.com/jmshai/tomedrop.git
cd tomedrop
app/build.sh
```

This creates `dist/TomeDrop.app` and `dist/TomeDrop.dmg`.

To run the end-to-end tests, which need Python 3 and only use temporary folders:

```sh
cd app
swiftc -swift-version 5 -O -D TESTING -o /tmp/tomedrop-test Zip.swift Epub.swift Position.swift Progress.swift Library.swift Server.swift main.swift
python3 ../tests/test.py /tmp/tomedrop-test
python3 ../tests/progress.py /tmp/tomedrop-test
```

| File | Purpose |
|---|---|
| `app/Library.swift` | Watching, importing, syncing and removing books |
| `app/Position.swift`, `app/Progress.swift` | Converting and syncing reading positions |
| `app/Epub.swift`, `app/Zip.swift` | Reading EPUB files and changing covers |
| `app/Server.swift` | The OPDS catalog, download page and local interface |
| `app/main.swift` | The Mac app, window and menu bar item |
| `gui.html` | The interface |

## Contributing

Bug reports and suggestions are welcome in [Issues](https://github.com/jmshai/tomedrop/issues). For e-reader problems, please include the device model and reading app. Leave out your catalog address, because it contains your private key.

## License

TomeDrop is free and open source under the [MIT License](LICENSE).

---

TomeDrop is an independent project and is not affiliated with Apple, Amazon, Calibre or any e-reader maker. Apple Books, iPhone, iPad and Mac are trademarks of Apple Inc.
