# Unpaint

Unpaint turns a flat-coloured painting (bold outlines, clear edges, few soft fades) into clean vector shapes. It is one Odin file with no dependencies beyond Odin's core library, and it runs on the CPU.

It finds the solid areas of colour first, then decides which area each blurred edge pixel belongs to, and fits every shared border once, so neighbouring shapes meet without gaps. Thin lines and whiskers become tapered strokes.

## Use

```
odin build . -o:speed -no-bounds-check -out:unpaint.exe
unpaint.exe picture.png shapes.txt picture.svg
```

- `picture.png`: the painting, on a plain background.
- `shapes.txt`: named colours and shapes, one per line, for a drawing engine that reads them.
- `picture.svg`: optional, the same drawing as an SVG.

## Eyes

A text file beside the picture with the same name (`picture.txt`) can say where the eyes are, in pixels. Unpaint then adds a closed eyelid for each to `shapes.txt`.

```
eye 509,352
eye 640,360 wide
lid 580,295 20,13 -15
```

`wide` is for an eye the first try misses. `lid` draws a lid by hand: middle, half width and height, degrees clockwise. The lid still grows over a glint it misses unless the line ends in `exact`.

## Check the results

`judge.py` draws every PNG in a folder and compares each result with its painting.

```
uv run --with opencv-python-headless,numpy,resvg-py judge.py unpaint.exe PICTURES OUT
```

Add `--against` (and `--with vtracer`) to score VTracer on the same pictures.

On the 581 cartoon heads it was made for, about 1.2 % of each subject's pixels differ visibly from the painting (median).

## Limits

- Photos and soft, painterly shading are not what it is for.
- A few specks of one or two pixels can remain beside dark lines.
