# Packages

A package is a project (`astra.toml`, see `STAGE12.md`) that other projects import. It
comes from a GitHub repository or from a folder. There is no registry: GitHub is where
packages are, and `owner/repository` is how they are found.

You need [Git](https://git-scm.com) in `PATH` for packages from GitHub (not for
folders, and not to build), and the compiler written in Astra
(`bash tools/bootstrap.sh`).

## In short

```
astra new app
cd app
astra add owner/json              newest version, now in astra.toml and astra.lock
```
```
#use json
process main() { io.println(json.value()); }
```
```
astra run
```

Commit `astra.toml` and `astra.lock`. Do not commit `packages\`; `astra install` makes
it again from the lock.

## Commands

They act on the project in the current folder.

| Command | Does |
|---|---|
| `astra add OWNER/REPO` | adds the newest version (below: Which version) |
| `astra add OWNER/REPO@v1.2.0` | adds exactly that tag |
| `astra add OWNER/REPO@main` | adds a branch: the commit it has now is locked |
| `astra add OWNER/REPO@<40 hex digits>` | adds exactly that commit |
| `astra add --path ../lib` | adds the package in a folder |
| `astra add NAME --path ../lib` | the same, called NAME in this project |
| `astra add OWNER/REPO --as NAME` | the same for GitHub |
| `astra add NAME@1.2.0 --from-global` | uses a globally installed package |
| `astra remove NAME` | takes the dependency out |
| `astra install` | makes `packages\` what `astra.lock` says; chooses only what the lock lacks |
| `astra update [NAME]` | newer versions, of everything or of one package |
| `astra list`, `astra tree` | what is locked, and which package needs it |
| `astra add OWNER/REPO[@REF] --global` | installs for this user, below |
| `astra remove NAME[@VERSION] --global`, `install`, `update`, `list --global` | the same for these |
| `astra clean --package-cache` | deletes the downloaded archives |

`--offline` (add, remove, install, update) fails where the network would be needed.
`--verbose` tells more. `add` for a package that is there already changes its version.
The source can be written `owner/repo`, `https://github.com/owner/repo` or with `.git`
at the end; other hosts, `http://` and `git@...` are refused.

There is no `astra search`: GitHub's search does not know which repositories are Astra
packages.

Exit codes: 0 done; 1 the dependencies are wrong or cannot be satisfied; 2 wrong
command line; 3 Git, the network or a file failed. After an error `astra.toml` and
`astra.lock` are as they were.

## astra.toml

```toml
[package]
name = "app"
version = "0.1.0"

[dependencies]
json   = { git = "https://github.com/owner/json.git", version = "1.2.0" }
text   = { git = "owner/text", tag = "v0.3.0" }
web    = { git = "owner/web", branch = "main" }
exact  = { git = "owner/exact", rev = "0123456789abcdef0123456789abcdef01234567" }
tools  = { path = "../tools" }
shared = { global = "2.0.0" }
js     = { git = "owner/other-json", tag = "v1.0.0", package = "json" }
```

* The key is the package's own name, as its `astra.toml` has it; the name of the
  repository does not matter. With `package = "..."` the key may be anything.
* A dependency has one source: `git`, `path` or `global`. With `git` go exactly one of
  `version`, `tag`, `rev`, `branch`.
* `version = "1.2.0"` means 1.2.0 or later with the same first number that is not 0:
  1.x for 1.2.0, 0.3.x for 0.3.1. Prereleases count only if one of the same version is
  asked for.
* The standard TOML forms `json.git = "..."` and `[dependencies.json]` are read too.
  `add` and `remove` change only entries on one line `name = { ... }`.
* A key that is not in this list is an error, as everywhere in `astra.toml`.

## Making a package

A repository with an `astra.toml` at its top and a library:

```
astra.toml          [package] name = "json", version = "1.2.0"
src\lib.ast         what `#use json` imports
src\parser.ast      what `#use json.parser` imports
```

`[library] entry = "src/other.ast"` names another file. Without `src\lib.ast`, a file
`src\NAME.ast` is taken. A package without `src\main.ast` is a library: `astra check`
and `astra test` work, `astra build` says that there is no program.

To release a version, set it in `astra.toml`, commit, and push a tag like `v1.2.0` (or
`1.2.0`). A GitHub Release is such a tag with notes, so it needs nothing else; files
attached to a Release are not used. If tag and `astra.toml` differ, there is a warning,
and the tag decides whether the version fits.

## Importing

| In a source | Means |
|---|---|
| `#use json` | the library of the dependency `json`; use `json.value()` |
| `#use json.parser` | `parser.ast` beside that library; use `parser.parse()` |
| `#use text_tools` | the dependency `text-tools`: `-` is written `_` |
| `#use std.io`, `#use "file.ast"` | as always |

* Only what the package itself declares in `[dependencies]` can be imported. What a
  dependency needs is not visible to the project, and the other way round.
* A file of a package can import files of the same package, its dependencies and `std`.
* A package is compiled once, whoever imports it, and only `pub` declarations are seen.
* With `--file`, or `astra build p.ast`, there are no packages.

## Which version

`astra add OWNER/REPO` takes the highest tag that is a version by
[Semantic Versioning](https://semver.org) and no prerelease. 1.10.0 is higher than
1.9.0. Other tags (`release-one`) are not guessed at: if there is no version tag, the
command says so and asks for a tag, branch or commit.

A name after `@` that is both a tag and a branch is refused. A commit needs all 40
digits.

**One version of a package per build.** If several packages need the same one, the
highest version that suits all is taken. If none does, nothing is changed:

```
error: no single version suits everybody who needs owner/json
       this project wants tag v1.0.0
       web wants version 1.2.0
```

Two different packages with the same name, and packages that depend on each other in a
circle, are errors too. Older versions of the packages in between are not tried; name
one of them exactly to choose it.

## astra.lock

Written by the commands above, never by a build. It has every package, also indirect
ones, sorted by name:

```
# Written by astra. Do not edit: change astra.toml, or run `astra update`.
format = 1
integrity = "<SHA-256 of what follows>"

[[package]]
name = "json"
version = "1.2.0"
source = "github"
repository = "owner/json"
tag = "v1.2.0"
commit = "<40 hex digits>"
checksum = "<SHA-256 of the files>"
dependencies = "text"

[[package]]
name = "tools"
version = "0.1.0"
source = "path"
path = "../tools"
fingerprint = "<SHA-256 of what counts in its astra.toml>"
```

* A locked version stays while it fits `astra.toml`. Only `update`, or `add` of the same
  package, changes it. If a tag was moved on GitHub, `update` warns and keeps the commit.
* `checksum` covers the path, size and content of every file, not dates.
* The same dependencies and tags give the same file, byte for byte.
* An edited or cut file, and one with a merge conflict, is refused with a hint. CRLF
  line ends are fine.

## What a build does

It reads `astra.toml` and `astra.lock`, compares every installed package with its
checksum, and compiles. It uses no network and installs nothing. If something is
missing, was changed or no longer fits, it stops:

```
error: not installed: json
       run: astra install
```

Installed files are not meant to be edited: `install` replaces a package that was
changed (with a warning). To work on a package, use it with `path`.

A package's objects are in the project's build cache like all others, so another
version compiles again only what differs.

## Folders

`path` starts at the project that has the entry, uses `/`, and cannot be absolute.
Nothing is copied: a change there is seen by the next build. If the name, version,
dependencies or library in its `astra.toml` change, run `astra install`. A package from
GitHub cannot depend on a folder. None of this needs a network.

## Global packages

`astra add OWNER/REPO --global` installs a package and what it needs for the current
Windows user, in

```
%LOCALAPPDATA%\Astra\            or the full path in ASTRA_HOME
    packages\NAME\VERSION-COMMIT\
    global.lock
    cache\
```

Several versions can be there at once. No project uses them by itself. One that wants
to says so:

```toml
json = { global = "1.2.0" }
```

or `astra add json@1.2.0 --from-global`. The lock then has `source = "global"` with the
commit and checksum, so another machine needs the same package installed globally; the
error message has the command. What the global package needs is taken from the global
installation too.

**Which one is used:** always the source in `astra.toml`. An import that is not declared
is an error even if a global package has that name. If the project also gets the same
repository from GitHub, the copy in `packages\` is used and has to be the same commit.

`remove --global` deletes a package once no other global installation needs it. It does
not know which projects use it; they say that it is missing. `install --global` repairs,
`update --global` takes newer versions of what was not named exactly, and replaces the
old ones.

## Cache and offline use

Every download is kept as `cache\archives\<checksum>.tar`. Before use it is read and
hashed again; a damaged one is downloaded again. It is separate from the build cache.

Without a network: building, `list`, `tree`, folders, and `install` of everything that
is in the cache.

## Private repositories

Git's own login is used (`git config credential.helper`). If you can `git clone` it
over HTTPS without being asked, Astra can use it. Astra never asks for, stores or prints
a password or token, and refuses a URL that has one.

## Security

What comes from GitHub is not trusted:

* only HTTPS to github.com; Git checks the certificate and that the files belong to the
  commit; `checksum` checks them again on every machine;
* nothing in a package is run: no install scripts, hooks or filters (also not through
  `.gitattributes`). There is no setting for one. A package's code runs when you run a program that uses it;
* the archive is unpacked by Astra after every path was checked. Refused: absolute paths,
  `..`, `\`, `:`, control and non-ASCII characters, names of Windows devices, `.git`, names
  that end in a dot or space, two names that are the same on Windows, links, submodules;
* limits: 4096 files, 16 MiB a file, 32 MiB in all, paths of 150 characters. Git is
  stopped at the latest when it has written 256 MiB, or after 10 minutes;
* a lock file is checked in the same way: it cannot name a folder elsewhere;
* packages are unpacked under another name and renamed when they are complete.

What this does not do: it does not judge the code. Read what you add. A checksum tells
that a file did not change, not that its author is honest. Git obeys the user's own
settings, `url.*.insteadOf` and proxies included.

## Limits

* GitHub only; Git has to be installed. A package is a whole repository, not a folder
  in it.
* One version of a package per program. 199 packages, 250 modules, packages included.
* Paths of 259 characters in all, as elsewhere in Astra.
* Downloads happen one after the other.
* The lock file belongs to a project; those inside dependencies are not used.
