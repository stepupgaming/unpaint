# Unpaint

![Five cartoon heads: the paintings above, the vector drawings Unpaint made from them below](images/hero.png)

Unpaint turns a flat-coloured painting (bold outlines, clear edges, few soft fades) into clean vector shapes. It is one Odin file with no dependencies beyond Odin's core library, and it runs on the CPU.

It finds the solid areas of colour first, then decides which area each blurred edge pixel belongs to, and fits every shared border once, so neighbouring shapes meet without gaps. Thin lines and whiskers become tapered strokes.

## Against other tracers

![Close-ups of a tiger's brow and a samurai's eye: the painting, Unpaint, VTracer and ImageTracer](images/close-up.png)

Every tenth painting from a set of 581 cartoon heads, 59 in all, drawn by each tool and compared with the painting pixel by pixel. All figures are medians.

| | Unpaint | VTracer | ImageTracer |
|---|---|---|---|
| Pixels visibly off | **1.2 %** | 7.5 % | 6.5 % |
| Largest patch of wrong colour | **5 px** | 48 px | 1,319 px |
| Shapes used | **125** | 1,022 | 3,736 |
| Closest to the painting | **59 of 59** | 0 | 0 |

Unpaint was tuned on this kind of picture and the other two were not; they also take any image, photos included. VTracer got the better of two detailed settings on each painting, ImageTracer the best of three. VTracer is a little faster: 0.15 to 0.24 s a picture, depending on the setting, to Unpaint's 0.3 s. "Visibly off" means a colour distance above 10 in CIELAB, counted inside the subject.

## Use

```
odin build . -o:speed -no-bounds-check -out:unpaint.exe
unpaint.exe examples/tiger.png tiger-shapes.txt tiger.svg
```

The [examples](examples) folder holds three paintings and the SVGs Unpaint makes from them.

- The painting: a PNG on a plain background.
- The shapes: a text file of named colours and shapes, one per line, for a drawing engine that reads them. A shape marked `through` is a hole: the engine should cut it out of everything below.
- The SVG: optional, the same drawing for a browser or an editor.

## Eyes

A text file beside the picture with the same name (`picture.txt`) can say where the eyes are, in pixels. Unpaint then adds a closed eyelid for each to the shapes file.

```
eye 509,352
eye 640,360 wide
lid 580,295 20,13 -15
```

`wide` is for an eye the first try misses. `lid` draws a lid by hand: middle, half width and height, degrees clockwise. The lid still grows over a glint it misses unless the line ends in `exact`.

## Check the results

`judge.py` draws every PNG in a folder and compares each result with its painting.

```
uv run --with opencv-python-headless,numpy,resvg-py judge.py unpaint.exe examples out
```

Add `--against` (and `--with vtracer`) to score VTracer on the same pictures, and `--also=NAME=FOLDER` to score SVGs any other tool made.

## Limits

- Photos and soft, painterly shading are not what it is for.
- A few specks of one or two pixels can remain beside dark lines.
