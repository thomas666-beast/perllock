# PerlLock

A zero-dependency dependency manager for Perl projects, in the spirit of Carton.
It uses only core Perl modules and shells out to `cpanm`.

## Usage

    perllock install            # install from perl.lock if present, else from cpanfile
    perllock install --update   # ignore perl.lock, resolve fresh, rewrite perl.lock
    perllock install --without test,develop   # skip phases (fresh resolve only)
    perllock check              # compare cpanfile, perl.lock and local/
    perllock outdated [--fail]   # newer CPAN releases than perl.lock pins
    perllock exec COMMAND ...   # run a command with local/ on PERL5LIB and PATH
    perllock pack SCRIPT -o OUT [-I LIBDIR ...]   # build a single-file script
    perllock version

Commit `cpanfile` and `perl.lock`. Do not commit `local/`.

## How it works

1. `install` without a lock runs `cpanm -L local.tmp --installdeps` and records
   every installed distribution (from `.meta/*/install.json`) in `perl.lock`.
2. `install` with a lock writes a `02packages.details.txt` from the lock and runs
   cpanm with `--mirror-only --mirror-index`, so only the locked tarballs can be
   chosen. Anything not in the lock fails instead of falling back to CPAN.
3. Installs go into `local.tmp` under an exclusive `flock` and are swapped into
   `local/` only on success. A failed run leaves the old `local/` untouched.
4. After a locked install, every installed distribution is compared with the lock.

## Single-file build

    perllock pack bin/perllock -I lib -o dist/perllock

The output embeds every `.pm` under the given lib directories and serves them
through an `@INC` hook. It needs only a `perl` binary.

## Limits

- `pack` refuses XS and other compiled files (`.so`, `.bundle`, `.dll`, `.xs`).
- `pack` blanks the script's `use FindBin;` and `use lib ...;` lines.
- Only the runtime, build, test and configure phases are installed and checked.
- No `--without`, `--deployment` or feature flags yet.
- `.packlist` files inside `local/` record the temporary `local.tmp` path.
- Windows is untested.

## Tests

    prove -l t                          # offline tests
    PERLLOCK_LIVE=1 prove -lv xt        # real cpanm and network

## Integrity

`perl.lock` stores a SHA256 per distribution, computed from the tarball cpanm
downloaded on the first resolve. Locked installs abort if a tarball's hash
differs. This is trust-on-first-use, and the check runs after cpanm has built
into `local.tmp`. Locks written before checksums existed still install; run
`perllock install --update` to add them.

## Packer options

    perllock pack bin/perllock -I lib -o dist/perllock --strip-pod --shake

- `--strip-pod` removes POD from embedded modules and keeps line numbers.
- `--shake` embeds only modules reachable through `use`, `require` and
  `use parent|base`. Add modules loaded by computed names with `--include`.
- `--check` runs `perl -c` on the result. It is implied by the two options above.

## Releasing

    perl tools/release                              # tests, build, checksum, smoke test
    perl tools/release --bump 0.002 --tag           # also bump $VERSION, commit and tag v0.002

The script never pushes. Output goes to `dist/perllock-VERSION` and
`dist/perllock-VERSION.sha256`.
