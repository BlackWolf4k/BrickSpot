# BrickSpot

Shows a LEGO building manual next to the live picture of an iPhone above your bricks. Point at a piece that a step needs, and it lights up among the loose bricks on the table.

Everything runs on this Mac, without internet and without an AI service.

## Two versions

| | Release | Debug |
|---|---|---|
| Where it is | `Releases/0.4/BrickSpot.app` | `BrickSpot.app` in this folder |
| What for | to build with, and to pass on to other Macs | to make the search better |
| Manual | asks for one the first time, then opens the last one on the page where you left off | opens the last one, or the one in `Manuals`, by itself |
| Reading it | at every start, while you use it already | once; the result is saved next to the PDF |
| Camera | takes your iPhone by itself | asks once, and remembers it |
| Settings | the camera | the camera, the iPad, and Calibrate |
| When you take a lit piece | its light goes out | its light goes out, and it is counted |
| What is saved | where the last manual is, and its open page | your settings, and what you say about the lights, on your NAS |
| When its window closes | ends at once | ends as soon as the NAS has everything |

Both find bricks in the same way. The code for the NAS, for the iPad, for Calibrate, for counting pieces and for saving is not in the Release at all.

## Start the Release

It runs on any Mac with an Apple chip (M1 or later) and macOS 26 or later. Nothing has to be installed, and it needs nothing but itself: copy `BrickSpot.app`, about 140 MB, to wherever you like, and double-click it.

1. **Allow the camera.** macOS asks for it at the first start on each Mac.
2. **Open a manual.** Drop the PDF on the window, or click "Choose PDF…". "Find a manual" opens the page of the LEGO Group where they are. BrickSpot turns to the first step, measures how high the camera is and finds the bricks; that takes 5 to 8 seconds. Meanwhile it reads the drawings, page by page: those of the first steps are there after about ten seconds, those of the last ones after about 70. Until then, the parts boxes work already.
3. **Bring the iPhone**, see "Set up the camera". BrickSpot takes it by itself as soon as it shows up. It only asks if there are several, or none at all.

**The next time**, BrickSpot opens the same manual on the page where you left off. It keeps only two things for that, in its settings on this Mac: where the PDF is, and the open page. Both are saved whenever you turn a page, so it does not matter how the app ends. If the PDF was moved or deleted, the start page says so; choose it again, and it opens on the same page. If it is in your Documents, Desktop or Downloads folder or on a network drive, macOS may ask once whether BrickSpot may open files there.

Everything else is forgotten when the app ends, and it writes no other files. What also stays on the Mac comes from macOS: that BrickSpot may use the camera, and a small cache for the graphics processor in a temporary folder. Whenever you choose a file, macOS notes the last folder and the like for the app; BrickSpot takes that back when it ends.

**If macOS stops it:** after AirDrop or a download, a message says that Apple could not check BrickSpot. For that check, the app would have to come from a paid developer account. Click Done, open System Settings > Privacy & Security, scroll down to Security, and click "Open Anyway". The button is there for about an hour. macOS asks for the password once, and never stops this copy again. From a USB stick or a shared folder, it opens right away. If there is no such button, take the mark off that AirDrop or the browser has put on the app:

```bash
xattr -dr com.apple.quarantine /Applications/BrickSpot.app
```

So far, only the manual of set 10367 has been tried. Others should work as well if they show a numbered step with a parts box, and a parts list at the end. If a PDF is not a building manual, BrickSpot says so and goes back to its start page.

Before you give the app to somebody else, look at the terms mentioned under "Sources and licences".

## Start the Debug version

Double-click `BrickSpot.app` in this folder. It opens the manual in the `Manuals` folder by itself.

- macOS asks once whether BrickSpot may open files in your Documents folder, and once whether it may use the camera. It needs both.
- A new manual is read through once, which takes about a minute for set 10367. The result is saved next to the PDF as a `.brickindex` file.
- Leave the app in this folder: it finds the manual, the samples and the place of the storage next to it.

## Set up the camera

1. Put a plain white sheet on the table and spread the bricks on it. They may touch, but what lies under another piece cannot be found. The colour of the lamp hardly matters, but the sheet does: on dark wood, most bricks are not found.
2. Hold the iPhone above them, pointing straight down, as low as the pile allows: 30 cm is best, and shows 40 × 30 cm of the table. It works up to about 60 cm, but the higher it is, the more small pieces stay dark, see "What to expect". You can change the height at any time: BrickSpot notices it by itself, measures again and takes a new photo with flash. After about ten seconds everything lights up where it is now.
3. Keep Wi-Fi and Bluetooth on, and sign in to the same Apple Account on the iPhone and the Mac. Then the iPhone shows up as a camera by itself (Apple calls this Continuity Camera).
4. The Release takes it at once. The Debug version asks the first time, and remembers the answer.

A few bricks should lie on their own, without touching others: by their real size, BrickSpot can tell how high the camera is. If it can't, it says so.

Keep shadows off the table, for example that of the box. Dark grey looks black in a shadow, and then the flash is needed more often.

If the picture stands still, the iPhone has paused its camera, for example because somebody used it. Tap Resume on the iPhone, or lock it again.

## Use

The left half shows one page of the manual, the right half the live picture. As soon as a page is open, BrickSpot looks for everything its steps need, without lighting anything up. Rest the pointer on a piece in the manual, and all its matches light up in the live picture for as long as you stay there. Click the piece to keep them lit.

| To | Do this |
|---|---|
| see where a piece lies | point at it in a drawing, a parts box or the parts list |
| keep it lit | click it |
| say which part a piece in the manual is | right-click it |
| put a piece away | Esc, a click on an empty spot, or turn the page |
| say that a light is right | double-click the light*, or just take the piece† |
| say that a light is wrong | right-click it and choose "Wrong Piece"* |
| say that a brick was missed | double-click the brick* |
| keep the table with everything you marked | the Save button above the live picture, or ⌘S* |
| turn pages | arrow keys, space bar, two-finger swipe, mouse wheel, or a click at the left or right edge |
| jump | slider at the bottom edge, ⌘↑ for the first step, ⌘L for the parts list |
| zoom | pinch, or ⌘+ and ⌘−; ⌘0 fits the page to the window |
| open another manual | drop a PDF on the window, or ⌘O |
| read a manual again | File > Read Manual Again† |
| switch cameras | menu at the top right |
| forget everything and search again, with flash | ⌘R |
| look closer at the bricks | turn the mouse wheel over the live picture, or pinch or swipe with two fingers on a trackpad |
| move the enlarged picture | hold the right mouse button down and drag |
| see the whole table again | the button above the live picture that says how much it is enlarged, such as 2.2× |
| turn the live picture | ⌘T |
| switch the flash off for good | Camera > Use the Flash When Needed |
| open the settings | ⌘, |

\* In the Debug version while Calibrate is on, see "Settings".
† In the Debug version. The Release reads the manual at every start, and does not count what you take.

**In the drawings, only the pieces from the step's parts box can be pointed at and clicked**, and never more of a part than the box says. If the drawing does not tell which one it is, the matches of all it may be light up, dashed, and a click asks you. It offers only parts from that box, and a click anywhere else closes the question again. Your answer counts for every drawing that shows the piece.

**A solid light** means the piece is there. **A dashed one** is a close match, but could be a part that looks much the same.

**In the enlarged picture**, the lights stay on their bricks, and small arrows at the rim point to those that are out of sight.

**The height of the camera** as it was measured last shows above the live picture in the Debug version. "About" means that BrickSpot is not sure.

**When you take a piece**, its light goes out. In the Release, that is all.

The Debug version also counts the piece and notes that the light was right. If it turns up again somewhere on the table within 30 seconds, you only moved it or had a look at it: the count goes back, and nothing is learned from it. If you took a wrong one, click "Wrong piece?" once the count is complete: BrickSpot takes the piece back and looks again.

**One bag at a time.** If the manual numbers its bags, BrickSpot expects the parts of the bag that the open page belongs to. Everything else can still be found, but where two parts look alike, the one from that bag comes first.

### Settings

The Release only has the first two, and forgets what you chose there when it ends.

- **Resolution** and **Frame rate** of the live picture, out of what the camera offers. A larger picture tells small bricks apart better. All waiting times are counted in frames, so with more of them, changes are noticed sooner.
- **iPad** offers BrickSpot to an iPad's browser, see "On an iPad".
- **Calibrate** lets you say with clicks whether lights are right, wrong or missing. It is only there if a storage is set up, because otherwise nothing of it could be kept. Without it, only the pieces you take count. What you say can be kept, with the pictures of that moment, so that the search can be improved with it. When you have gone through the lights and marked what was wrong or missed, save the table: tables you have checked yourself are what the search learns most from. See "What is collected".

## On an iPad

There are two ways. Both show the manual and the live picture, next to each other or one above the other, and you tap pieces instead of pointing at them.

### In Safari, without a developer account

This needs the Debug version on the Mac. The Mac does all the work, and the iPhone stays the camera. The iPad only opens a page that BrickSpot offers in your own network. Nothing has to be installed there, and neither an Apple developer account nor Developer Mode is needed.

1. On the Mac, open the settings (⌘,) and tick "Use BrickSpot on an iPad".
2. Point the iPad's camera at the code that shows up there, and open the link.
3. For an icon of its own and the whole screen, tap Share in Safari and then "Add to Home Screen".

- BrickSpot's window has to stay open on the Mac, and both have to be in the same Wi-Fi. The Mac stays awake as long as an iPad is connected.
- If the iPad's screen goes dark while you build, choose a longer time in its own settings, under Display & Brightness > Auto-Lock.
- Only those who have the code get in. "New Code" locks out everybody who has used the old one. The pictures are not encrypted on their way through your network.
- macOS may ask whether BrickSpot may accept connections from the network. This is what for.
- If the link does not open, put the IP address of the Mac in place of its name, and leave the rest as it is: `http://192.168.1.20:27425/#…`. The address is in System Settings > Wi-Fi > Details.
- To open another manual or change the settings, go to the Mac.

| To | Do this |
|---|---|
| light up a piece | tap it, or let a finger rest on it and move it about |
| turn pages | swipe, tap at the left or right edge, or use the arrows and the slider |
| zoom | pinch, and drag to move the page |
| put a piece away | tap an empty spot |
| say that a light is right or wrong | hold a finger on it* |
| say that a brick was missed | double-tap the brick* |

\* While Calibrate is on.

### As an app of its own, with a developer account

This one does everything on the iPad, without a Mac. An iPad cannot use an iPhone as its camera, so it needs a camera of its own above the table: mount the iPad 30 to 45 cm above the bricks, or connect a USB-C camera. It has neither the storage nor Calibrate, and it brings the parts library along, but no manual: open the PDF with it once, and it reads it.

Apple lets an iPad only start apps that a paid developer account has signed. If they come through TestFlight, Developer Mode is not needed:

1. In Xcode, sign in under Settings > Accounts. Your Team ID is at developer.apple.com, in the membership details of your account.
2. Run `./build-ipad.sh ABCDE12345` with your Team ID. It makes `Versions/iPad/BrickSpot.ipa`.
3. At appstoreconnect.apple.com, add an app with the bundle ID `local.brickspot.ipad`.
4. Upload the file with Apple's app Transporter.
5. In the app's TestFlight tab, add yourself as an internal tester. Then TestFlight on the iPad offers BrickSpot. After 90 days it needs a new upload.

`./build-ipad.sh` without a number makes `Versions/iPad/BrickSpot (not signed).ipa`, for whoever wants to sign it in another way. An iPad does not take it like that.

The app was tested in the simulator, which has no camera. The iPad's own camera with its flash, and the way through TestFlight, are still untried.

## How a piece is found

1. **The camera.** How high the camera is follows from the bricks themselves, whenever it is switched on or the whole picture has moved. No height is given in advance. First, every piece that lies on its own is compared by its form with the 3D shapes of all parts of the set that have such a colour. The real size of a part and its size in the picture give the height, and each piece votes for the one that it fits. Then all of these pieces are laid over the picture together, at each of the three heights with the most votes, and height and tilt are adjusted until the outlines meet the edges. At last, up to 16 kinds of parts, those of the open bag first, are searched in the whole pile and laid over it in the same way, which tells it to about 1 %. If two heights fit almost equally well, this last step decides between them. The height from before is only one more to try. In a heap where nothing lies on its own, the studs take the place of the pieces, because their size and distance are always the same. If room light is not enough, a photo with flash is, and if nothing agrees, the app says that it cannot tell. The photo with flash also makes the result more exact. All of this takes about a second. In `Tuning.swift` and `SinglePieces.swift`.
2. **The light.** Three times a second the app measures how the light falls on the bricks compared with the white table: how bright and how full of contrast they look, how much light they mirror, and whether it has a tint. For this it takes evenly coloured areas with sharp edges, a quarter of the picture at a time, and remembers the last three looks at the whole picture. The colours it looks for follow the result. A sudden change counts at once, small ones only if they last. During a flash nothing is measured, and what was remembered is dropped.
3. **The edges.** The search takes a single frame, evens out the light and finds all edges. Then it lays the exact outline of the part on them: every side it can lie on, in every direction. The shape comes from the LDraw parts library. A side counts as more likely the lower the part lies on it; what hardly holds, like a brick that leans on a stud below it, is tried too. This is the bulk of the work, and the graphics processor does it.
4. **The colours.** For every place that is left, it compares the pixels inside the outline with the colour of the part, and those outside with the table and with other colours. This does not depend on closed edges, because the edge between two touching bricks of the same colour is often invisible. There are usually several ways to lay a part on the same spot. All of them are judged, and the best one counts. How much each clue is worth was learned from tables on which it is known what lies where, see "Train the search".
5. **Look-alikes.** Other parts of the set with such a colour are laid over the same place, larger and smaller ones, down to 40 % of its size. Each of them counts once, in the way it fits best; larger ones are tried on every side they can lie on. Parts from bags that are not open now are taken to be there ten times less often than their looks say (`unexpected` in `Finder.swift`). Only if none of them fits about as well is the light a solid one. A small piece has so little outline that it could always be nothing at all, for example a corner of something larger. Where plain table is all around a place, apart from narrow shadows, that is ruled out, and only the question remains which part it is (`nothingApart` in `Finder.swift`). Lines inside a place that the part does not have speak against it, but only if both lights show them, and little on rounded parts, because reflections look the same. Nothing lights up on the orange cable but the cable itself, because its ends look like an axle from above.
6. **Clear pieces.** The table and the edges underneath shine through them, so they are judged with weights of their own. If a larger clear part of the set fits there too, the smaller one is probably just a corner of it.
7. **The flash.** It is only used if room light does not show as many certain places as the open page needs. The photo and the live picture are then judged together: a place gets all points for what the photo shows, and 40 % of those for what the live picture shows there. Where two bricks of the same colour touch, one of the pictures often shows the edge between them and the other does not. One photo serves all pages and clicks until 2 % of the picture has changed, which is about seven plates 2 × 3. Until then, only the spots where something was taken or moved are judged by the live picture alone. If pieces are still missing after the photo, the live picture is searched once more by itself: now and then it clearly shows a piece that the flash does not. Such a piece gets a dashed light.

What was found is remembered until something changes at that spot. The app glances at the live picture six times a second, shrunk to 64 × 48 points, to notice that. After ten minutes without any change, the camera rests.

The manual side works in a different way: it lays the same 3D shapes over the lines of the drawings, which are exact, so nothing had to be learned from examples there. The two sides share the shapes, the colours and the list of parts.

### Numbers to change

How the camera works, in `App/Camera/Capture.swift`. The first two are also in the settings window:

| Name | Now | Meaning |
|---|---|---|
| `size` | 1920 × 1440 | largest live picture to use |
| `framesPerSecond` | 24 | how smooth the live picture is; the search takes single frames |
| `glance` | 4 frames | from one glance that notices changes to the next: 0.17 s at 24 per second |
| `search` | 20 frames | how long the table has to be still before a new picture is searched: 0.83 s |
| `light` | `search` / 2.5 | from one measurement of the light to the next: 0.33 s |
| `restsAfter`, `restsUnseenAfter` | 10 min, 3 min | when the camera rests; the second counts if the window is out of sight |

Which places light up, in `Packages/PieceFinder/Sources/PieceFinder/Rules.swift`:

| Name | Now | Meaning |
|---|---|---|
| `close` | 90 % | doubtful places are shown from this match on |
| `fair` | 80 % | if that leaves nothing at all, those above this match are shown |
| `sure` | 75 %, 90 %, 98 % | chance from which on a light is solid: with flash, in room light, and in room light for colours nobody has measured yet |
| `doubtful` | 20 %, 40 % | least chance of a dashed light: alone, and next to solid ones |

The match says how closely the picture fits the part. The chance also takes into account which other parts would fit there.

After changing a number, run `./build-app.sh`.

An iPhone 14 offers a Mac 1920 × 1440 at most, at up to 60 frames per second. That is as wide as 1080p and shows a third more of the table.

BrickSpot uses one camera of the iPhone only. A Mac gets the wide-angle one as "Desk View", but then the iPhone takes both pictures through that same lens, so they show no depth. Little would be gained by it: measured with one picture through each lens, half of the heights are within 1.5 mm and nine out of ten within 4 mm, which would turn fewer than 10 of 407 pieces on the labelled tables into solid lights.

## What is collected

The Release collects nothing: the code for it is not in it. The rest of this section is about the Debug version.

Without the file `Config/storage.json` next to the app, nothing is kept, and Calibrate and the Save button are not there. With it, BrickSpot sends what you say about the lights, and pictures of the table, to a folder on another computer of yours, such as a NAS:

```json
{ "host": "nas", "path": "/home/bricks", "gigabytes": 25 }
```

- `host` is what you would type after `sftp`. The connection has to work without a password, because BrickSpot uses the `ssh` of macOS with your own settings. macOS may ask once whether BrickSpot may use the local network.
- `path` is a folder that exists already. BrickSpot makes the folders `gold`, `reports` and `recordings` in it.
- Everything goes there straight from memory. No picture is written to the disk of this Mac.
- While Calibrate is on, every report comes with a clip: 9 seconds before it and 5 after. The film of the last 20 seconds is only kept in memory.
- `gold` holds the tables you saved: the live picture, the last photo with flash if there is one, and a `.json` file with every mark, which says what lies where, what was missed and which lights were wrong. `…_marked.jpg` shows the marks in the picture, so that you can look through them. Saving takes no extra photo. These tables are never thrown away. To take one back, delete its files.
- The rest is a ring: when it is full, the oldest files make room for new ones. A fifth of what `gold` leaves is for `reports`, the rest for `recordings`, so that long recordings never push out what you said.
- If the NAS sleeps, the files wait in memory, and BrickSpot tries again. When you quit, it disappears at once, but only ends when everything is there, or after 25 seconds at most.
- During that time, macOS may tell you that BrickSpot runs in the background. If you switch that off in System Settings > General > Login Items & Extensions, macOS ends BrickSpot whenever it has no visible window. Reports that have not arrived by then are lost.
- The file is not part of the git repository.

`swift run depottool ../../Config/storage.json` in `Packages/Depot` lists, fetches and removes files there.

## What to expect

- **Manual:** only the building pages are analysed (10 to 201 in set 10367). Covers, advertising and explanations are just shown. Of the 1,170 pieces in the parts boxes, 1,081 (92 %) can be clicked in a drawing. The rest can be clicked in the box itself. A third of them are clear orange pieces, which are hard to tell from what shines through them.
- **Camera:** tested on seven tables, each with the bricks of one bag, by asking for every part of that bag. How high the camera is matters most:

  | Table | Camera | Pieces | Solid light | Dashed | Dark | Lights on something else |
  |---|---|---|---|---|---|---|
  | bag 5, three times | 30 to 31 cm | 280 | 252 (90 %) | 10 | 18 | 1 solid, 6 dashed |
  | bag 6, with many clear pieces | 39 cm | 114 | 78 (68 %) | 9 | 27 | 2 dashed |
  | bag 7, with many small pieces | 39 cm | 124 | 63 (51 %) | 10 | 51 | 2 solid, 6 dashed |
  | bag 8, nearly all black, in a pile | 39 cm | 131 | 51 (39 %) | 4 | 76 | 2 solid, 5 dashed |
  | bag 9, nearly all black and small, in a pile | 31 cm | 178 | 86 (48 %) | 15 | 77 | none |

  A few pieces look like either of two kinds and are counted for both. Of bags 7 and 8, three more solid lights lie at the edge of the pile, where it was not noted which piece is which. For parts that show in room light this counts the live picture only; with the photo, which the app takes for almost every page, 111 pieces of bag 9 get a solid light. The search has learned its numbers from the first two rows, and its rules were improved with the help of the others.
- **Two tables saved in the app on 29 December:** 54 of 61 pieces get a solid light, and four dashed ones are on something else. Three more solid lights are on pieces that nobody marked, and fit what the photo shows there. The search has learned no numbers from these tables, but its rules were improved with their help.
- **Other tables:** on another table, 71 of 101 labelled pieces get a solid light and 6 a dashed one, and 2 dashed lights are on something else. On four tables saved in the app on 28 December, 108 of 137 marked pieces get a light, 98 of them a solid one.
- **What stays dark:** mostly small pieces when the camera is high, black pieces that touch or cover other black ones, and pieces that lie on a narrow side, half under others, or in a deep shadow. White bricks are hard to see on a white table; the set has three.
- **Flash:** counting every kind on each of the first four tables, 91 of 172 needed it. For the others, the live picture is enough.
- **Time:** measured on an M2 by leafing through all 62 pages of bags 7, 8 and 9 that need bricks. The first page takes 5 to 8 seconds, including the start of the camera, its height and a photo with flash. Every other page takes 1.1 seconds on average, with the first light after 0.2; up to 5 if parts are missing, and next to nothing if all its parts are known already. After that, a piece lights up about 0.1 seconds after the pointer has come to rest on it.
- **Graphics processor:** it straightens the pictures, finds the edges and compares every part with the whole table, which takes 0.2 seconds for an average page. Laying the best candidates exactly over their places is the larger part, and keeps five to six cores of the processor busy.
- **Look-alikes:** some parts look the same from above, for example a plate 1 × 2 and a tile 1 × 2 that lie upside down. They get a dashed light, or none.
- **Missing shapes:** the library has none for the two black wings (6483067) and the sword (6295400), so these cannot be lit up. The orange cable (6553759) is found by its colour and length.
- Page 9 (the minifigure) has no numbered steps, so its drawings cannot be clicked. Its parts are in the parts list on pages 204 to 206.

## Change it

- `./build-app.sh` builds the Debug version anew and replaces `BrickSpot.app`. Quit BrickSpot first.
- `./build-app.sh release` builds the Release, into a folder of `Releases` that is named after the version. That number is `MARKETING_VERSION` in the project.
- `./build-ipad.sh` builds the app for the iPad, see "On an iPad".
- `BrickSpot.xcodeproj` opens the project in Xcode, where the two versions are the configurations Debug and Release.

What only the Debug version has stands between `#if !RELEASE` and `#endif` in the code. Only the Release is built with `RELEASE`, and it leaves out the package `Depot` and the page for the iPad.

| Folder | Content |
|---|---|
| `App` | the window: manual, import popup, camera side; `App/Share` offers it to an iPad's browser |
| `Packages/ManualKit` | reads manuals and recognises pieces in drawings |
| `Packages/PieceFinder` | finds pieces in camera pictures |
| `Packages/BrickParts` | reads shapes from the parts library |
| `Packages/Depot` | keeps what is collected on another computer |
| `Library` | the parts library and the list of element numbers, as downloaded; every build puts them into the app |
| `Manuals` | the manuals |
| `Samples` | pictures of the table, to try and test without a camera |
| `Tools` | the script that trains the search, and one that moves working files to the other computer |
| `Releases` | the Release, one folder for each version |
| `Versions` | the app for the iPad, and older versions that were kept, such as 0.1 (git tag `v0.1`), which still needs this folder for the parts library |
| `Config` | app settings, and the certificate BrickSpot is signed with |

- The project is a git repository, and `git push nas main` copies it to the NAS. The apps, the manuals, the downloads in `Library`, the certificate and the place of the storage are left out of it, see `.gitignore`.
- Mac and iPad share nearly all of the code. What differs is in `App/Support/Platform.swift`, and in `MouseCanvas.swift` and `TouchCanvas.swift` next to `App/Manual/PageCanvas.swift`. The page for Safari is `App/Share/page.html` with its `page.css` and `page.js`.
- `Config/signing.keychain-db` holds a certificate that is only for BrickSpot on this Mac. Thanks to it, macOS keeps the permissions after a new build. Without the file the app still builds, but macOS asks again.
- Raise `ManualIndex.currentVersion` whenever the recognition of drawings changes. Saved results are then made anew.
- Tests: `swift test` in each folder of `Packages`. Some of them use the manual, the library and the samples. See "What training and tests need".
- `swift run -c release manualtool` in `Packages/ManualKit` lists the commands for looking into a manual. `findtool` in `Packages/PieceFinder` does the same for camera pictures; `findtool ../../Library reports` compares the search with what was reported, and `findtool ../../Library judge 05` or `judge gold/<name>` says how well it does on a table.
- The Debug version can be operated and photographed by a script, see `App/Support/Tour.swift`. Such runs collect nothing, unless they are given a storage of their own with `-storage`.
- The hidden `.build` folders in `Packages` only speed up building and testing. They take up to 1.1 GB and can be deleted.
- `python3 Tools/stow.py <folder>` keeps this Mac free of large working files, such as test builds and measurements: it packs a folder, copies it to `claude` next to `gold` on the other computer, reads everything back and compares it. Then the folder can be deleted here. `--list` shows what is there, `--fetch` brings a part of it back.

### Train the search

The search counts 59 clues at every place, for example how many millimetres of the outline can be seen clearly. How much each of them is worth is in `Packages/PieceFinder/Sources/PieceFinder/Weights.swift`, with separate numbers for the flash and for room light, and for solid and clear pieces. `Tools/learn.py` learns these numbers:

1. **Collect.** On every picture of a table where it is known what lies where, the search looks for every part that is there, and for some that are not. All candidates for a place are written down with their clues.
2. **Compare.** What is known says for each candidate whether it is right, wrong or open.
3. **Learn.** The numbers are adjusted in 1,500 small steps until the right candidate of each place gets the best score, or none does where nothing right was found. A clearer line can never count less than a fainter one. Tables you have saved count three times as much.
4. **Judge.** Every table is judged with numbers that were learned from the others only.
5. **Keep the better ones.** With `--write` the new numbers replace the present ones, but only if your saved tables come out at least as well. The numbers in use are older than the first saved tables: learning with those did not make the search better so far.

On the four labelled tables, the numbers in use light up 337 of 407 pieces, with 8 wrong lights. A rating made by hand, with the limits that suit it best, finds 229 with as many wrong ones. On five tables that the numbers in use have never seen, it is 120 of 156 marked pieces with 3 wrong lights, against 78 with 5.

It learns only when you start it. The app never changes these numbers while it runs; it only follows the light. `python3 Tools/learn.py --help` lists the options. It needs Python 3 with numpy.

### What training and tests need

Measured on an M2 with 16 GB:

| | Time | Pictures | Storage |
|---|---|---|---|
| Numbers in use, solid pieces | 10 minutes to collect, 12 seconds to learn | 8, of four tables | 3.7 MB |
| Numbers in use, clear pieces | 40 seconds to collect, half a minute to learn and compare | 10, of five tables | 4.7 MB, 3.7 of them the same as above |
| Learning from everything known so far | 16 minutes to collect, 2 to learn and compare | 28, of 16 tables | 13 MB |
| All 125 tests | 4 to 5 minutes, most of it for the four labelled tables | 14, of seven tables | 6.7 MB, and 164 MB for the manual and the parts library |

Collecting writes up to 18 MB of numbers, which are no longer needed after that. A saved table takes about 1.5 MB on the other computer.

### Samples

Each sample is a live frame and a photo with flash of the same table, for example `05_live.jpg` and `05_flash.jpg`. To look through them in the app, choose "Recorded samples" as the camera.

`05_pieces.txt`, `07_pieces.txt`, `10_pieces.txt` and `11_pieces.txt` say what lies where: x and y in the live frame, then the element numbers it could be, or a question mark. `kit.txt` lists the elements of the set and how many there are.

To record more, start the Debug version with `-record <folder>`; `App/Support/Recorder.swift` says how. Save the frame as `12_live.jpg` and the photo as `12_flash.jpg`.

## Sources and licences

- **Manual:** [LEGO building instructions for set 10367](https://www.lego.com/en-us/service/building-instructions/10367), file [6597293.pdf](https://assets.prod.dbix.i.lego.com/pdf/10367/6597293.pdf). It belongs to the LEGO Group and is here for personal use only.
- **Shapes:** [LDraw Parts Library](https://library.ldraw.org) by its authors, who are named in each file. Licensed under [CC BY 4.0](http://creativecommons.org/licenses/by/4.0/), some files under [CC BY 2.0](http://creativecommons.org/licenses/by/2.0/); see the [LDraw notes](https://library.ldraw.org/library/official/CAreadme.txt). The downloaded files are unchanged, also in the app, which names them in "About BrickSpot". BrickSpot modifies the shapes when it reads them: it adds the dents under the studs.
- **Element numbers:** `elements.csv.gz` from [Rebrickable](https://rebrickable.com/downloads/). Their website did not let their terms be read automatically, so look at them before you pass the app on.

LEGO® is a trademark of the LEGO Group, which does not sponsor, authorise or endorse BrickSpot. If you ever share this project, leave out `Manuals`, and mind the LEGO Group's [Fair Play](https://www.lego.com/en-us/legal/notices-and-policies/fair-play) rules.
