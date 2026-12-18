# Write: words in, handwriting out

**Write**, in the design studio, takes words and has the pen write them out by hand: a
note you typed, the text of a web page, or the text of a PDF. It can summarise them
first, so a long article becomes a note, half a sheet or a full sheet.

## Using it

1. Open the design studio and choose **Write**.
2. Choose where the words come from:
   - **Text**: type or paste them.
   - **Link**: the address of a web page, or of a PDF on the web.
   - **PDF**: a PDF on this device.
3. Leave **Summarise first** off to write the words as they are, or switch it on and
   choose a length (**Short note**, **Half a sheet**, **A full sheet**) and a form
   (**Paragraphs** or **Key points**).
4. Choose the **Handwriting** and its **Size**.
5. Choose **Write it out** or **Summarise**. The words appear for you to read and change.
6. Choose **Place on the sheet**. The writing goes on the page as a text box inside a
   12 mm margin, on the selected pen. From there it is checked, framed and plotted like
   any other design.

Under the words the panel says how many words there are and how many sheets they take
in the chosen handwriting and size.

## More than one sheet

Words that do not fit one sheet run on to the next. The button reads **Place sheet 1
of 3**: place it, plot it, come back to Write, and **Place sheet 2 of 3** puts the next
sheet's words in place of the first. Load fresh paper before plotting each one.

Changing the words, the handwriting or the size divides the sheets again and starts
from sheet 1. The sheets still to come are kept only while Penlift is open; they are
not saved in the project.

## What leaves the device

| You chose | What is sent, and where |
|---|---|
| Text or a PDF, written as it is | Nothing. |
| A link, written as it is | Penlift opens the page from this device, as a browser would. Nothing goes to Claude. |
| Summarise first | The words are sent to Anthropic's API to be summarised, with the length asked for. |

A summary is paid for the same way as Generate: Penlift's AI through your Penlift
account where that is set up, your own Anthropic API key, or on the Mac a Claude Console
sign-in. Set any of them up under **Generate**, which opens on the Penlift sign-in and
keeps the key field behind **Use my own Anthropic API key**. Through Penlift's AI the words go to the
Penlift service and on to Anthropic, and only the first 100,000 characters of a long
source are sent (400,000 with a key of your own). Writing words out as
they are needs neither.

## What it reads, and what it does not

- **Web pages.** Write keeps the text of the page's article and drops menus, scripts
  and styling. It is a reader for ordinary articles, not a browser: a page that needs a
  sign-in, or that builds itself as it loads, gives no words. Copy the words and paste
  them under Text instead. Notices and lists of links that sit inside the article itself
  come through with it, so read the words before placing them.
- **PDFs.** Write reads the text a PDF holds and joins the lines of each paragraph back
  together. A scanned PDF holds pictures of its pages and no text, so it gives no words.
  A PDF locked with a password is not opened. At most 500 pages are read.
- **YouTube.** A video's words cannot be read from a link: YouTube gives its captions
  only to its own player. Open the video, choose **Show transcript**, copy it, and paste
  it under Text.
- **Size.** Pages and PDFs up to 25 MB. A source longer than about 400,000 characters is
  summarised from its first part only, and the panel says so.
- **Addresses.** Only pages on the public web are opened, always over HTTPS. Addresses
  on this device or the local network are refused.

## Characters

A lettering has shapes for a limited set of characters. Marks it lacks are swapped for
ones it has: curly quotes for straight ones, a long dash for a hyphen, an accented
letter for the plain letter. A character with no stand-in, such as one from another
alphabet, is left out, and the panel lists what was left out before you place anything.

## Limits

- A summary is Claude's reading of the source. Read it before it goes on paper.
- The length asked for follows what a sheet holds in the chosen handwriting and size.
  Claude does not always land on it, so a "full sheet" can run a few lines on to a
  second sheet; shorten it in the panel.
- A full sheet of handwriting is a long plot. The Check screen gives the time before
  it starts.
