package PerlLock;
use strict;
use warnings;
use Digest::SHA ();
use Fcntl qw(:flock);
use File::Find ();
use File::Path qw(make_path remove_tree);
use File::Spec ();
use IO::Compress::Gzip qw(gzip $GzipError);
use PerlLock::Lock;
use PerlLock::CPANfile;
use PerlLock::Check;
use PerlLock::Install;

our $VERSION = '0.004';

my %VALID_PHASE = map { $_ => 1 } qw(configure build runtime test develop);

sub new {
    my ($class, %a) = @_;
    return bless {
        root   => (defined $a{root} ? $a{root} : '.'),
        runner => ($a{runner} || sub { system(@_) }),
        cpanm  => $a{cpanm},
        mirror => $a{mirror},
    }, $class;
}

sub root       { $_[0]{root} }
sub local_dir  { "$_[0]{root}/local" }
sub lock_path  { "$_[0]{root}/perl.lock" }
sub cache_dir  { "$_[0]{root}/vendor/cache" }

sub _target {
    my ($mod, $spec) = @_;
    return "$mod\@$1" if defined $spec && $spec =~ /\A\s*==\s*(\S+)\s*\z/;
    return $mod;
}

sub _sha256_file {
    my ($path) = @_;
    open my $fh, '<', $path or die "Cannot read $path: $!\n";
    binmode $fh;
    my $hex = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh;
    return $hex;
}

sub _tarball_hashes {
    my ($dir, $installed) = @_;
    my %h;
    for my $name (keys %$installed) {
        my $file = "$dir/authors/id/$installed->{$name}{pathname}";
        $h{$name} = _sha256_file($file) if -f $file;
    }
    return \%h;
}

sub _cache_problems {
    my ($dir, $lock) = @_;
    my (@msgs, @bad);
    for my $name (sort keys %$lock) {
        my $d = $lock->{$name};
        unless (defined $d->{sha256}) {
            push @msgs, "perl.lock has no sha256 for $name; run 'perllock install --update' first";
            next;
        }
        my $f = "$dir/authors/id/$d->{pathname}";
        unless (-f $f) { push @msgs, "$name is missing from vendor/cache"; next }
        if (_sha256_file($f) ne $d->{sha256}) {
            push @msgs, "sha256 mismatch for $name in vendor/cache";
            push @bad, $f;
        }
    }
    return (\@msgs, \@bad);
}

sub _verify {
    my ($reqs, $installed) = @_;
    my %prov;
    for my $d (values %$installed) {
        my $p = $d->{provides} || {};
        $prov{$_} = $p->{$_} for keys %$p;
    }
    my @problems;
    for my $mod (sort keys %$reqs) {
        my $spec = $reqs->{$mod};
        if ($mod eq 'perl') {
            my $ok = eval { PerlLock::Check::satisfies("$]", $spec) };
            push @problems, "perl $spec required, running $]" unless $ok;
            next;
        }
        if (exists $prov{$mod}) {
            my $ok = eval { PerlLock::Check::satisfies($prov{$mod}, $spec) };
            my $have = defined $prov{$mod} ? $prov{$mod} : 'undef';
            push @problems, "$mod $spec required but cpanm installed $have" unless $ok;
        }
        elsif (!PerlLock::Check::_find_in_inc($mod)) {
            push @problems, "$mod was not installed";
        }
    }
    return @problems;
}

sub install {
    my ($self, %o) = @_;
    my $root  = $self->{root};
    my $local = $self->local_dir;
    my $tmp   = "$root/local.tmp";
    my $old   = "$root/local.old";
    my $saved = "$root/local.dists";
    my $cache = $self->cache_dir;

    my @without = @{ $o{without} || [] };
    for my $p (@without) { die "unknown phase '$p'\n" unless $VALID_PHASE{$p} }
    my %skip = map { $_ => 1 } @without;
    my @phases = grep { !$skip{$_} } PerlLock::Lock->default_phases;

    open my $lfh, '>>', "$root/.perllock.lock" or die "Cannot open lock file: $!\n";
    flock($lfh, LOCK_EX | LOCK_NB)
        or die "another perllock process is running in $root\n";

    my $use_lock = (-f $self->lock_path && !$o{update}) ? 1 : 0;
    die "no cpanfile and no perl.lock in $root\n"
        unless $use_lock || -f "$root/cpanfile";
    die "--without only applies to a fresh resolve; use --update or remove perl.lock\n"
        if $use_lock && @without;
    die "--cached requires perl.lock and cannot be combined with --update\n"
        if $o{cached} && !$use_lock;

    if ($o{cached}) {
        my ($msgs) = _cache_problems($cache, PerlLock::Lock->read_lock($self->lock_path));
        die "vendor/cache cannot be used:\n  " . join("\n  ", @$msgs) . "\n" if @$msgs;
    }

    remove_tree($tmp, $old, $saved);
    make_path($tmp);

    my ($locked, $installed);
    my $ok = eval {
        if ($use_lock) {
            $locked = PerlLock::Lock->read_lock($self->lock_path);
            PerlLock::Install->install_locked(
                local      => $tmp,
                dists      => $locked,
                save_dists => ($o{cached} ? undef : $saved),
                runner     => $self->{runner},
                cpanm      => $self->{cpanm},
                mirror     => ($o{cached} ? $cache : $self->{mirror}),
            );
            $installed = PerlLock::Lock->read_installs($tmp);

            my $hashes = $o{cached} ? {} : _tarball_hashes($saved, $installed);
            for my $name (sort keys %$installed) {
                my $want = $locked->{$name}
                    or die "installed $name is not in perl.lock\n";
                die "pathname mismatch for $name: got $installed->{$name}{pathname}, "
                  . "locked $want->{pathname}\n"
                    if $installed->{$name}{pathname} ne $want->{pathname};
                next if $o{cached} || !defined $want->{sha256};
                my $got = $hashes->{$name}
                    or die "no tarball saved for $name; cannot verify sha256\n";
                die "sha256 mismatch for $name\n  expected $want->{sha256}\n  got      $got\n"
                    if $got ne $want->{sha256};
            }
        }
        else {
            my $reqs = PerlLock::CPANfile->parse_file("$root/cpanfile")
                         ->requirements(phases => \@phases);
            my @targets = map { _target($_, $reqs->{$_}) }
                          grep { $_ ne 'perl' } sort keys %$reqs;
            if (@targets) {
                my @cmd = (($self->{cpanm} || 'cpanm'), '--notest',
                           '--save-dists', $saved, '-L', $tmp, @targets);
                $self->{runner}->(@cmd) == 0 or die "cpanm failed\n";
            }
            $installed = PerlLock::Lock->read_installs($tmp);
            my @bad = _verify($reqs, $installed);
            die "requirements not satisfied after install:\n  " . join("\n  ", @bad) . "\n"
                if @bad;

            my $hashes = _tarball_hashes($saved, $installed);
            $installed->{$_}{sha256} = $hashes->{$_} for keys %$hashes;
        }
        1;
    };
    unless ($ok) {
        my $e = $@ || "install failed\n";
        remove_tree($tmp, $saved);
        die $e;
    }
    remove_tree($saved);

    if (-d $local) {
        rename $local, $old or do {
            my $err = $!; remove_tree($tmp);
            die "Cannot move $local aside: $err\n";
        };
    }
    unless (rename $tmp, $local) {
        my $err = $!;
        rename $old, $local if -d $old;
        remove_tree($tmp);
        die "Cannot move $tmp to $local: $err\n";
    }
    remove_tree($old);

    PerlLock::Lock->write_lock($self->lock_path, $installed, phases => \@phases)
        unless $use_lock;
    return $installed;
}

sub bundle {
    my ($self, %o) = @_;
    my $root  = $self->{root};
    my $cache = $self->cache_dir;
    my $tmp   = "$root/local.bundle";

    open my $lfh, '>>', "$root/.perllock.lock" or die "Cannot open lock file: $!\n";
    flock($lfh, LOCK_EX | LOCK_NB)
        or die "another perllock process is running in $root\n";

    die "perl.lock not found; run 'perllock install' first\n" unless -f $self->lock_path;
    my $locked = PerlLock::Lock->read_lock($self->lock_path);
    my @nosha  = grep { !defined $locked->{$_}{sha256} } sort keys %$locked;
    die "perl.lock has no sha256 for @nosha; run 'perllock install --update' first\n" if @nosha;

    remove_tree($tmp);
    make_path($tmp, $cache);

    my $ok = eval {
        PerlLock::Install->install_locked(
            local      => $tmp,
            dists      => $locked,
            save_dists => $cache,
            runner     => $self->{runner},
            cpanm      => $self->{cpanm},
            mirror     => $self->{mirror},
        );
        my ($msgs, $bad) = _cache_problems($cache, $locked);
        if (@$msgs) {
            unlink @$bad;
            die "bundle failed:\n  " . join("\n  ", @$msgs) . "\n";
        }

        my %keep = map { $locked->{$_}{pathname} => 1 } keys %$locked;
        my $base = "$cache/authors/id";
        my @stale;
        File::Find::find({ no_chdir => 1, wanted => sub {
            my $f = $File::Find::name;
            return unless -f $f && $f =~ /\.(?:tar\.gz|tgz|tar\.bz2|zip)\z/;
            (my $rel = File::Spec->abs2rel($f, $base)) =~ s{\\}{/}g;
            push @stale, $f unless $keep{$rel};
        } }, $base) if -d $base;
        unlink @stale;

        make_path("$cache/modules");
        my $text = PerlLock::Install->build_index($locked);
        gzip(\$text => "$cache/modules/02packages.details.txt.gz")
            or die "gzip failed: $GzipError\n";
        1;
    };
    my $err = $@;
    remove_tree($tmp);
    die $err || "bundle failed\n" unless $ok;
    return scalar keys %$locked;
}

1;

__END__

=head1 NAME

PerlLock - zero-dependency dependency manager for Perl projects

=head1 SYNOPSIS

Command line:

    perllock install                  # install from perl.lock, or resolve cpanfile
    perllock install --update         # re-resolve and rewrite perl.lock
    perllock install --without test   # skip phases (fresh resolve only)
    perllock install --cached         # install offline from vendor/cache
    perllock bundle                   # fill vendor/cache with the locked tarballs
    perllock check                    # compare cpanfile, perl.lock and local/
    perllock outdated [--fail]        # list newer CPAN releases
    perllock exec perl script.pl      # run with local/ on PERL5LIB and PATH
    perllock pack bin/app -I lib -o dist/app --strip-pod --shake
    perllock dist [--init] [--test]   # build a CPAN tarball
    perllock version

From Perl:

    use PerlLock;

    my $pl = PerlLock->new(root => '/path/to/project');
    $pl->install;                       # honours perl.lock when present
    $pl->install(update => 1);          # resolve again and rewrite the lock
    $pl->install(without => ['test']);  # leave out a phase
    $pl->bundle;                        # populate vendor/cache

=head1 DESCRIPTION

PerlLock manages a project's CPAN dependencies using only core Perl modules
and the C<cpanm> program. It reads a C<cpanfile>, installs the modules into a
project-local C<local/> directory, and records the exact distributions it
installed in C<perl.lock>, together with a SHA256 checksum for each tarball.

An install that finds a C<perl.lock> is I<pinned>: PerlLock writes a
C<02packages.details.txt> from the lock and runs C<cpanm> with
C<--mirror-only> and C<--mirror-index>, so only the locked distributions can
be chosen. Anything missing from the lock makes the install fail; it never
falls back to the latest release on CPAN.

Installs are built in C<local.tmp> while an exclusive C<flock> is held on
C<.perllock.lock>, and swapped into C<local/> only after every check has
passed. A failed install leaves the previous C<local/> untouched.

=head1 METHODS

=head2 new

    my $pl = PerlLock->new(root => $dir, runner => $coderef,
                           cpanm => $path, mirror => $url_or_dir);

Creates an object for the project in C<$dir> (default C<.>). C<runner> is a
code reference that runs a command list and returns its C<system> result; it
exists so tests can replace C<cpanm>. C<cpanm> overrides the program name and
C<mirror> overrides the CPAN mirror used for pinned installs.

=head2 root, local_dir, lock_path, cache_dir

Return the project root, C<root/local>, C<root/perl.lock> and
C<root/vendor/cache>.

=head2 install

    $pl->install(update => 0, cached => 0, without => []);

Installs the dependencies and returns a hash reference of the installed
distributions.

Without a C<perl.lock> (or with C<update>), the modules of the phases
C<configure>, C<build>, C<runtime> and C<test> are passed to C<cpanm>
as targets; an exact requirement such as C<< == 1.2 >> becomes
C<Module@1.2>. Every requirement is then checked against what was installed,
the tarball checksums are computed, and C<perl.lock> is written.

With a C<perl.lock>, the install is pinned as described above, every
installed distribution must have the locked C<pathname>, and each tarball
must match its locked C<sha256>.

C<without> lists phases to skip and is only valid for a fresh resolve.
C<cached> installs from C<vendor/cache> only, after checking that every
tarball exists and matches its checksum, before C<cpanm> runs.

=head2 bundle

    my $count = $pl->bundle;

Downloads the tarballs listed in C<perl.lock> into C<vendor/cache>, verifies
their checksums, removes tarballs that are no longer locked, and writes
C<modules/02packages.details.txt.gz>. Returns the number of distributions.
The lock must contain checksums; run C<install --update> first if it does not.

=head1 FILES

=over 4

=item cpanfile

The requirements, in the format described in L<Module::CPANfile>. PerlLock
parses it with its own small implementation.

=item perl.lock

JSON with C<lock_version>, the installed C<phases>, and one entry per
distribution containing C<pathname>, C<version>, C<provides> and C<sha256>.
Commit this file.

=item local/

The installed modules. Do not commit this directory.

=item vendor/cache/

Tarballs written by C<bundle>, in C<authors/id/...> layout. It can be
committed for offline or air-gapped installs.

=item dist.json

Author, license and extra prerequisites used by C<perllock dist>.

=back

=head1 LIMITATIONS

The first checksum recorded for a distribution is trusted on first use; it
shows that a tarball did not change later, not who published it. Outside
C<--cached> mode, checksums are verified after C<cpanm> has built into
C<local.tmp>. Only the C<configure>, C<build>, C<runtime> and C<test> phases
are installed. Windows is untested.

=head1 SEE ALSO

L<cpanm>, L<Carton>, L<Module::CPANfile>, L<CPAN::Meta::Spec>

=head1 AUTHOR

Your Name <you@example.com>

=head1 LICENSE

This library is free software; you can redistribute it and/or modify it under
the same terms as Perl itself.

=cut
