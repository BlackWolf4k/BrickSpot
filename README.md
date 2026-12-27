# BrickSpot

Shows a LEGO building manual as a book that fills the window. Click a piece that a step needs, and the window switches to the live picture of an iPhone, where that piece is lit up among the loose bricks on the table.

Everything runs on this Mac, without internet and without an AI service.

## Start

Double-click `BrickSpot.app`. It opens the manual in the `Manuals` folder by itself.

- macOS asks once whether BrickSpot may open files in your Documents folder, and once whether it may use the camera. It needs both.
- A new manual is read through once, which takes about 25 seconds for set 10367. The result is saved next to the PDF as a `.brickindex` file.
- The app has to stay in this folder, because it also uses `Library` and `Samples`.

## Set up the camera

1. Put a plain white sheet on the table and spread the bricks on it. They may touch, but what lies under another piece cannot be found.
2. Hold the iPhone above them, 30 to 45 cm high, pointing straight down. Up to about 60 cm works, but fewer pieces are found.
3. Keep Wi-Fi and Bluetooth on. The iPhone shows up as a camera by itself (Apple calls this Continuity Camera).
4. Click a piece in the manual. The first time, BrickSpot asks which camera to use and remembers the answer.

Keep shadows off the table, for example that of the box. Dark grey looks black in a shadow, and then the flash is needed more often.

## Use

| To | Do this |
|---|---|
| look for a piece | click it in a drawing, a parts box or the parts list |
| say which part a piece is | right-click it |
| go back to the manual | "Manual" button at the top, or Esc |
| turn pages | arrow keys, space bar, two-finger swipe, mouse wheel, or a click at the left or right edge |
| jump | slider at the bottom edge, ⌘↑ for the first step, ⌘L for the parts list |
| zoom | pinch, or ⌘+ and ⌘−; ⌘0 fits the pages to the window |
| open another manual | drop a PDF on the window, or ⌘O |
| read a manual again | File > Read Manual Again |
| switch cameras | menu at the top right of the camera side |
| search once more, with flash | ⌘R |
| turn the live picture | ⌘T |
| switch the flash off for good | Camera > Use the Flash When Needed |

**In the drawings, only the pieces from the step's parts box can be clicked**, and never more of a part than the box says. If the app is not sure which one it is, it asks, and offers only parts from that box. Your answer counts for every drawing that shows the piece.

**On the camera side**, a solid light means the piece is there. A dashed one means it could be. Take a piece, and its light goes out and is counted.

## How a piece is found

1. The first time, the app works out from the bricks themselves how high the camera is and how it is tilted. This takes about three seconds and is remembered.
2. It takes a single frame of the live picture, evens out the light, and searches it for the one part you clicked: every side it can lie on, in every direction. The shape comes from the LDraw parts library.
3. Every place found is compared with similar parts of the whole set, so that a look-alike is not lit up.
4. If there are fewer certain places than the step needs, one photo with flash is taken and searched as well. What is certain already stays lit in the meantime.
5. After that, the app only glances at the live picture about six times a second, shrunk to 64 × 48 points. A new search starts when something on the table has changed.

The next piece is searched in the same frame, or the same flash photo, as long as the table has not changed.

### Numbers to change

They are in `App/Camera/Capture.swift`, for example for a better phone.

| Name | Now | Meaning |
|---|---|---|
| `width`, `height` | 1920 × 1440 | largest live picture to use |
| `framesPerSecond` | 24 | how smooth the live picture is; the search does not depend on it |
| `glancePause` | 160 ms | time between two glances |

An iPhone 14 offers a Mac 1920 × 1440 at most, at 30 or 60 frames per second. That is as wide as 1080p and shows a third more of the table.

## What to expect

- **Manual:** only the building pages are analysed (10 to 201 in set 10367). Covers, advertising and explanations are just shown. Of the 1,170 pieces in the parts boxes, 92 % can be clicked in a drawing. The rest can be clicked in the box itself.
- **Camera:** tested on two pictures of a table with 162 labelled pieces. About 9 of 10 pieces that a step needs were lit up, and none of the 113 solid lights was wrong. These pictures also served to tune the search, so expect a mistake now and then.
- **Flash:** about two thirds of the entries in the parts boxes do not need it.
- **Time:** a piece takes 0.4 to 1.3 seconds, or 3 to 4 seconds with flash. The very first search takes about 7 seconds, half of it for waking up the iPhone.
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
| `Library` | the parts library and the list of element numbers, as downloaded |
| `Manuals` | the manuals |
| `Samples` | pictures of the table, to try and test without a camera |
| `Config` | app settings, and the certificate BrickSpot is signed with |

- `Config/signing.keychain-db` holds a certificate that is only for BrickSpot on this Mac. Thanks to it, macOS keeps the permissions after a new build. Without the file the app still builds, but macOS asks again.
- Raise `ManualIndex.currentVersion` whenever the recognition of drawings changes. Saved results are then made anew.
- Tests: `swift test` in each folder of `Packages`. Some of them use the manual, the library and the samples.
- `swift run -c release manualtool` in `Packages/ManualKit` lists the commands for looking into a manual. `findtool` in `Packages/PieceFinder` does the same for camera pictures.
- Debug builds can be operated and photographed by a script, see `App/Support/Tour.swift`.
- The hidden `.build` folders in `Packages` only speed up building and testing. They can be deleted.

### Samples

Each sample is a live frame and a photo with flash of the same table, for example `05_live.jpg` and `05_flash.jpg`. To look through them in the app, choose "Recorded samples" as the camera.

`05_pieces.txt` and `07_pieces.txt` say what lies where: x and y in the live frame, then the element numbers it could be, or a question mark. `kit.txt` lists the elements of the set and how many there are.

To record more, start a debug build with `-record <folder>`; `App/Support/Recorder.swift` says how. Save the frame as `11_live.jpg` and the photo as `11_flash.jpg`.

## Sources and licences

- **Manual:** [LEGO building instructions for set 10367](https://www.lego.com/en-us/service/building-instructions/10367), file [6597293.pdf](https://assets.prod.dbix.i.lego.com/pdf/10367/6597293.pdf). It belongs to the LEGO Group and is here for personal use only.
- **Shapes:** [LDraw Parts Library](https://library.ldraw.org) by its authors, who are named in each file. Licensed under [CC BY 4.0](http://creativecommons.org/licenses/by/4.0/), some files under [CC BY 2.0](http://creativecommons.org/licenses/by/2.0/); see the [LDraw notes](https://library.ldraw.org/library/official/CAreadme.txt). The downloaded files are unchanged. BrickSpot modifies the shapes when it reads them: it adds the dents under the studs.
- **Element numbers:** `elements.csv.gz` from [Rebrickable](https://rebrickable.com/downloads/). Their website did not let their terms be read automatically, so look at them before you pass the app on.

LEGO® is a trademark of the LEGO Group, which does not sponsor, authorise or endorse BrickSpot. If you ever share this project, leave out `Manuals`, and mind the LEGO Group's [Fair Play](https://www.lego.com/en-us/legal/notices-and-policies/fair-play) rules.
