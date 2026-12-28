# BrickSpot

Shows a LEGO building manual next to the live picture of an iPhone above your bricks. Click a piece that a step needs, and it lights up among the loose bricks on the table.

Everything runs on this Mac, without internet and without an AI service.

## Start

Double-click `BrickSpot.app`. It opens the manual in the `Manuals` folder by itself.

- macOS asks once whether BrickSpot may open files in your Documents folder, and once whether it may use the camera. It needs both.
- A new manual is read through once, which takes about a minute for set 10367. The result is saved next to the PDF as a `.brickindex` file.
- The app has to stay in this folder, because it also uses `Library`, `Samples` and `Config`.

## Set up the camera

1. Put a plain white sheet on the table and spread the bricks on it. They may touch, but what lies under another piece cannot be found. The colour of the lamp hardly matters, but the sheet does: on dark wood, most bricks are not found.
2. Hold the iPhone above them, 30 to 45 cm high, pointing straight down. Up to about 60 cm works, but fewer pieces are found.
3. Keep Wi-Fi and Bluetooth on. The iPhone shows up as a camera by itself (Apple calls this Continuity Camera).
4. The first time, BrickSpot asks which camera to use and remembers the answer.

Keep shadows off the table, for example that of the box. Dark grey looks black in a shadow, and then the flash is needed more often.

If the picture stands still, the iPhone has paused its camera, for example because somebody used it. Tap Resume on the iPhone, or lock it again.

## Use

The left half shows one page of the manual, the right half the live picture. As soon as a page is open, BrickSpot looks for everything its steps need, so most pieces light up at once when you click them.

| To | Do this |
|---|---|
| look for a piece | click it in a drawing, a parts box or the parts list |
| say which part a piece in the manual is | right-click it |
| put a piece away | Esc, a click on an empty spot, or turn the page |
| say that a light is right | take the piece, or double-click the light* |
| say that a light is wrong | right-click it and choose "Wrong Piece"* |
| say that a brick was missed | double-click the brick* |
| turn pages | arrow keys, space bar, two-finger swipe, mouse wheel, or a click at the left or right edge |
| jump | slider at the bottom edge, ⌘↑ for the first step, ⌘L for the parts list |
| zoom | pinch, or ⌘+ and ⌘−; ⌘0 fits the page to the window |
| open another manual | drop a PDF on the window, or ⌘O |
| read a manual again | File > Read Manual Again |
| switch cameras | menu at the top right |
| forget everything and search again, with flash | ⌘R |
| turn the live picture | ⌘T |
| switch the flash off for good | Camera > Use the Flash When Needed |
| open the settings | ⌘, |

\* While Calibrate is on, see "Settings".

**In the drawings, only the pieces from the step's parts box can be clicked**, and never more of a part than the box says. If the app is not sure which one it is, it asks, and offers only parts from that box. Your answer counts for every drawing that shows the piece.

**A solid light** means the piece is there. **A dashed one** is a close match, but could be a part that looks much the same.

**When you take a piece**, its light goes out and it is counted. If it turns up again somewhere on the table within 30 seconds, you only moved it or had a look at it: the count goes back, and nothing is learned from it.

### Settings

- **Resolution** and **Frame rate** of the live picture, out of what the camera offers. A larger picture tells small bricks apart better. All waiting times are counted in frames, so with more of them, changes are noticed sooner.
- **Calibrate** lets you say with clicks whether lights are right, wrong or missing. Without it, only the pieces you take count. What you say can be kept, with the pictures of that moment, so that the search can be improved with it. See "What is collected".

## How a piece is found

1. **The camera.** The first time, the app works out from the bricks themselves how high the camera is and how it is tilted. This takes about two seconds, is remembered, and is checked again in the background.
2. **The light.** Three times a second the app measures how the light falls on the bricks compared with the white table: how bright and how full of contrast they look, how much light they mirror, and whether it has a tint. For this it takes evenly coloured areas with sharp edges, a quarter of the picture at a time, and remembers the last three looks at the whole picture. The colours it looks for follow the result. A sudden change counts at once, small ones only if they last. During a flash nothing is measured, and what was remembered is dropped.
3. **The edges.** The search takes a single frame, evens out the light and finds all edges. Then it lays the exact outline of the part on them: every side it can lie on, in every direction. The shape comes from the LDraw parts library. This is the bulk of the work, and the graphics processor does it.
4. **The colours.** For every place that is left, it compares the pixels inside the outline with the colour of the part, and those outside with the table and with other colours. This does not depend on closed edges, because the edge between two touching bricks of the same colour is often invisible.
5. **Look-alikes.** Similar parts of the set are laid over the same place. Only if none of them fits about as well is the light a solid one.
6. **The flash.** It is only used after a click, if room light does not show enough certain places. The photo with flash and the live picture are then judged together.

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

BrickSpot uses one camera of the iPhone only. A Mac gets the wide-angle one as "Desk View", but then the iPhone takes both pictures through that same lens, so they show no depth.

## What is collected

Without the file `Config/storage.json`, nothing is kept. With it, BrickSpot sends what you say about the lights, and pictures of the table, to a folder on another computer of yours, such as a NAS:

```json
{ "host": "nas", "path": "/home/bricks", "gigabytes": 25 }
```

- `host` is what you would type after `sftp`. The connection has to work without a password, because BrickSpot uses the `ssh` of macOS with your own settings. macOS may ask once whether BrickSpot may use the local network.
- `path` is a folder that exists already. BrickSpot makes the folders `reports` and `recordings` in it.
- Everything goes there straight from memory. No picture is written to the disk of this Mac.
- While Calibrate is on, every report comes with a clip: 9 seconds before it and 5 after. The film of the last 20 seconds is only kept in memory.
- The folder is a ring: when it is full, the oldest files make room for new ones. A fifth of the space is for `reports`, the rest for `recordings`, so that long recordings never push out what you said.
- If the NAS sleeps, the files wait in memory, and BrickSpot tries again. When you quit, it disappears at once, but only ends when everything is there, or after a minute.
- The file is not part of the git repository.

`swift run depottool ../../Config/storage.json` in `Packages/Depot` lists, fetches and removes files there.

## What to expect

- **Manual:** only the building pages are analysed (10 to 201 in set 10367). Covers, advertising and explanations are just shown. Of the 1,170 pieces in the parts boxes, 1,081 (92 %) can be clicked in a drawing. The rest can be clicked in the box itself. A third of them are clear orange pieces, which are hard to tell from what shines through them.
- **Camera:** tested on four tables with 394 labelled pieces. For 148 of the 172 kinds of part on them, the first light is right. Of the solid lights, 252 of 254 are right, of the dashed ones 37 of 49. These tables also served to tune the search. On a fifth one, which it had never seen, 57 of 101 labelled pieces got a solid light and 8 a dashed one, and 5 lights were on something else. Almost half of those that stayed dark were clear orange, and many others lay half under other pieces.
- **Flash:** 98 of those 172 kinds needed it. For the others, the live picture is enough.
- **Time:** on an M2, an open page is searched in 1 to 2 seconds. After that, its pieces light up at once. A piece that has not been searched for yet takes about a quarter of a second, or 1 to 2 seconds with flash.
- **Look-alikes:** some parts look the same from above, for example a plate 1 × 2 and a tile 1 × 2 that lie upside down. They get a dashed light, or none.
- **Missing shapes:** the library has none for the two black wings (6483067) and the sword (6295400), so these cannot be lit up. The orange cable (6553759) is found by its colour and length.
- Page 9 (the minifigure) has no numbered steps, so its drawings cannot be clicked. Its parts are in the parts list on pages 204 to 206.

## Change it

`./build-app.sh` builds the app anew and replaces `BrickSpot.app`. Quit BrickSpot first. `BrickSpot.xcodeproj` opens the project in Xcode.

| Folder | Content |
|---|---|
| `App` | the window: manual, import popup, camera side |
| `Packages/ManualKit` | reads manuals and recognises pieces in drawings |
| `Packages/PieceFinder` | finds pieces in camera pictures |
| `Packages/BrickParts` | reads shapes from the parts library |
| `Packages/Depot` | keeps what is collected on another computer |
| `Library` | the parts library and the list of element numbers, as downloaded |
| `Manuals` | the manuals |
| `Samples` | pictures of the table, to try and test without a camera |
| `Config` | app settings, and the certificate BrickSpot is signed with |

- The project is a git repository on this Mac only. The app, the manuals, the downloads in `Library`, the certificate and the place of the storage are left out of it, see `.gitignore`.
- `Config/signing.keychain-db` holds a certificate that is only for BrickSpot on this Mac. Thanks to it, macOS keeps the permissions after a new build. Without the file the app still builds, but macOS asks again.
- Raise `ManualIndex.currentVersion` whenever the recognition of drawings changes. Saved results are then made anew.
- Tests: `swift test` in each folder of `Packages`. Some of them use the manual, the library and the samples.
- `swift run -c release manualtool` in `Packages/ManualKit` lists the commands for looking into a manual. `findtool` in `Packages/PieceFinder` does the same for camera pictures; `findtool ../../Library reports` compares the search with what was reported.
- Debug builds can be operated and photographed by a script, see `App/Support/Tour.swift`. Such runs collect nothing, unless they are given a storage of their own with `-storage`.
- The hidden `.build` folders in `Packages` only speed up building and testing. They can be deleted.

### Samples

Each sample is a live frame and a photo with flash of the same table, for example `05_live.jpg` and `05_flash.jpg`. To look through them in the app, choose "Recorded samples" as the camera.

`05_pieces.txt`, `07_pieces.txt`, `10_pieces.txt` and `11_pieces.txt` say what lies where: x and y in the live frame, then the element numbers it could be, or a question mark. `kit.txt` lists the elements of the set and how many there are.

To record more, start a debug build with `-record <folder>`; `App/Support/Recorder.swift` says how. Save the frame as `12_live.jpg` and the photo as `12_flash.jpg`.

## Sources and licences

- **Manual:** [LEGO building instructions for set 10367](https://www.lego.com/en-us/service/building-instructions/10367), file [6597293.pdf](https://assets.prod.dbix.i.lego.com/pdf/10367/6597293.pdf). It belongs to the LEGO Group and is here for personal use only.
- **Shapes:** [LDraw Parts Library](https://library.ldraw.org) by its authors, who are named in each file. Licensed under [CC BY 4.0](http://creativecommons.org/licenses/by/4.0/), some files under [CC BY 2.0](http://creativecommons.org/licenses/by/2.0/); see the [LDraw notes](https://library.ldraw.org/library/official/CAreadme.txt). The downloaded files are unchanged. BrickSpot modifies the shapes when it reads them: it adds the dents under the studs.
- **Element numbers:** `elements.csv.gz` from [Rebrickable](https://rebrickable.com/downloads/). Their website did not let their terms be read automatically, so look at them before you pass the app on.

LEGO® is a trademark of the LEGO Group, which does not sponsor, authorise or endorse BrickSpot. If you ever share this project, leave out `Manuals`, and mind the LEGO Group's [Fair Play](https://www.lego.com/en-us/legal/notices-and-policies/fair-play) rules.
