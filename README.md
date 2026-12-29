# PerlLock

Reproducible Perl dependencies with **zero CPAN dependencies**.

PerlLock reads your `cpanfile`, installs the modules into a project-local
`local/` directory, and records the exact distributions and their SHA256
checksums in `perl.lock`. Later installs are pinned to that lock and verified
against it. It is written in core Perl and uses `cpanm` only to build modules.

## Why PerlLock

- **No bootstrap problem.** Everything it needs ships with Perl. The tool can
  also be packed into one self-contained file you copy anywhere.
- **Pinned installs.** With a `perl.lock`, only the locked distributions can
  be chosen. A missing one is an error, never a silent upgrade.
- **Checksums.** Each tarball is verified against the SHA256 in the lock.
- **Atomic installs.** Work happens in `local.tmp` and is swapped into
  `local/` only after every check passes. A failed install leaves your
  previous `local/` untouched.
- **One process at a time.** An exclusive lock on `.perllock.lock` stops two
  installs from corrupting each other.
- **Offline installs.** `perllock bundle` stores the locked tarballs in
  `vendor/cache`; `perllock install --cached` uses nothing else.
- **Built-in packer and CPAN builder.** Pack a script and its modules into one
  file, or build a CPAN tarball, with no extra tools.

## Requirements

- Perl 5.14 or newer
- [`cpanm`](https://metacpan.org/pod/App::cpanminus) in your `PATH`
- Linux, macOS or another Unix (Windows is untested)

## Installation

Copy the packed single file onto your `PATH`:

~~~
curl -L -o perllock https://example.com/you/perllock/releases/download/v0.004/perllock-0.004
chmod +x perllock
~~~

Or run it straight from a checkout:

~~~
git clone https://example.com/you/perllock.git
./perllock/bin/perllock version
~~~

## Quick start

Describe your dependencies in a `cpanfile`:

~~~perl
requires 'perl', '5.014';
requires 'JSON::PP', '2.27300';
requires 'Path::Tiny';

on test => sub {
    requires 'Test::Deep';
};
~~~

Install and lock them:

~~~
perllock install
git add cpanfile perl.lock
~~~

Run your code against the installed modules:

~~~
perllock exec perl script.pl
perllock exec prove -l t
~~~

Commit `perl.lock`. Anyone who runs `perllock install` afterwards gets exactly
the same distributions.

## Commands

| Command | What it does |
| --- | --- |
| `perllock install` | Install from `perl.lock`, or resolve the `cpanfile` and write a new lock |
| `perllock install --update` | Resolve again and rewrite `perl.lock` |
| `perllock install --without test` | Skip phases (fresh resolve only) |
| `perllock install --cached` | Install offline from `vendor/cache` |
| `perllock bundle` | Download the locked tarballs into `vendor/cache` |
| `perllock check` | Compare `cpanfile`, `perl.lock` and `local/` |
| `perllock outdated` | List locked distributions with newer CPAN releases |
| `perllock exec CMD...` | Run a command with `local/` on `PERL5LIB` and `PATH` |
| `perllock pack` | Build a single-file executable |
| `perllock dist` | Build a CPAN tarball |
| `perllock version` | Print the version |

## How pinning works

On a first install, PerlLock asks `cpanm` for your requirements, records what
was actually installed, computes the SHA256 of each saved tarball, and writes
`perl.lock`.

When a `perl.lock` exists, PerlLock generates a `02packages.details.txt` from
the lock and runs `cpanm` with `--mirror-only` and `--mirror-index`, so only
locked distributions are available. After the build it checks that every
installed distribution has the locked path and that each tarball matches its
checksum. Only then does it replace `local/`.

## Offline and CI installs

Fill the cache once, on a machine with network access:

~~~
perllock bundle
git add vendor/cache
~~~

Install later with no network:

~~~
perllock install --cached
~~~

Example Dockerfile (build the dependencies once, ship the finished `local/`):

~~~dockerfile
FROM perl:5.40 AS build
WORKDIR /app
COPY perllock cpanfile perl.lock ./
COPY vendor/cache vendor/cache
RUN ./perllock install --cached

FROM perl:5.40-slim
WORKDIR /app
COPY --from=build /app/local /app/local
COPY bin ./bin
COPY lib ./lib
ENV PERL5LIB=/app/local/lib/perl5:/app/lib
ENV PATH=/app/local/bin:$PATH
CMD ["perl", "bin/app"]
~~~

Use the same Perl version and OS family in both stages. Compiled modules are
tied to the operating system, CPU architecture and Perl version.

## Packing a script into one file

~~~
perllock pack bin/app -I lib -o dist/app --strip-pod --shake
~~~

The packer follows `use` and `require` statements, embeds the pure-Perl
modules it finds, and writes one executable file. Scanning is heuristic, so a
`require` whose module name is computed at run time cannot be detected.

Compiled (XS) modules are never packed, because a text file cannot carry a
shared library. The packer leaves them out, together with the pure-Perl parts
of the same distribution, prints a warning, and writes a
`# Not packed (must be installed where this file runs): ...` line at the top
of the output. Install those modules on the machine that runs the file, for
example with `perllock install`. Pass `--strict-xs` to make the packer refuse
instead.

## Building a CPAN distribution

~~~
perllock dist --init   # writes dist.json; edit author, license, repository
perllock dist          # writes dist/Name-VERSION.tar.gz
perllock dist --test   # also runs perl Makefile.PL, make, make test
~~~

The version comes from `$VERSION` in the main module and the abstract from its
POD `NAME` line. Prerequisites come from the `cpanfile` and `dist.json`;
`Makefile.PL`, `META.json` and `MANIFEST` are generated for you.

## Files

| File | Commit it? | Purpose |
| --- | --- | --- |
| `cpanfile` | yes | Your requirements |
| `perl.lock` | yes | Exact distributions and checksums |
| `vendor/cache/` | optional | Tarballs for offline installs |
| `dist.json` | yes | Metadata for `perllock dist` |
| `local/` | no | Installed modules |
| `.perllock.lock` | no | Process lock file |

## Limitations

- The first checksum recorded for a distribution is trusted. The lock proves a
  tarball did not change afterwards, not who published it.
- Only the `configure`, `build`, `runtime` and `test` phases are installed.
- The packer cannot see computed `require` statements.
- Compiled (XS) modules are never packed; they must be installed where the
  packed file runs.
- Windows is untested.

## Development

~~~
prove -l t
perl tools/release --bump 0.005 --tag
~~~

## License

Copyright (c) 2026 Your Real Name.

This is free software; you can redistribute it and/or modify it under the
same terms as the Perl 5 programming language system itself: either the GNU
General Public License, version 1 or (at your option) any later version, or
the Artistic License. See the [LICENSE](LICENSE) file.
