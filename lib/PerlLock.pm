package PerlLock;
use strict;
use warnings;
use Digest::SHA ();
use Fcntl qw(:flock);
use File::Path qw(make_path remove_tree);
use PerlLock::Lock;
use PerlLock::CPANfile;
use PerlLock::Check;
use PerlLock::Install;

our $VERSION = '0.001';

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

    remove_tree($tmp, $old, $saved);
    make_path($tmp);

    my ($locked, $installed);
    my $ok = eval {
        if ($use_lock) {
            $locked = PerlLock::Lock->read_lock($self->lock_path);
            PerlLock::Install->install_locked(
                local      => $tmp,
                dists      => $locked,
                save_dists => $saved,
                runner     => $self->{runner},
                cpanm      => $self->{cpanm},
                mirror     => $self->{mirror},
            );
            $installed = PerlLock::Lock->read_installs($tmp);

            my $hashes = _tarball_hashes($saved, $installed);
            for my $name (sort keys %$installed) {
                my $want = $locked->{$name}
                    or die "installed $name is not in perl.lock\n";
                die "pathname mismatch for $name: got $installed->{$name}{pathname}, "
                  . "locked $want->{pathname}\n"
                    if $installed->{$name}{pathname} ne $want->{pathname};
                next unless defined $want->{sha256};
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

1;
