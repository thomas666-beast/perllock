package PerlLock;
use strict;
use warnings;
use Fcntl qw(:flock);
use File::Path qw(make_path remove_tree);
use PerlLock::Lock;
use PerlLock::Install;

our $VERSION = '0.001';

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

sub install {
    my ($self, %o) = @_;
    my $root  = $self->{root};
    my $local = $self->local_dir;
    my $tmp   = "$root/local.tmp";
    my $old   = "$root/local.old";

    open my $lfh, '>>', "$root/.perllock.lock" or die "Cannot open lock file: $!\n";
    flock($lfh, LOCK_EX | LOCK_NB)
        or die "another perllock process is running in $root\n";

    my $use_lock = (-f $self->lock_path && !$o{update}) ? 1 : 0;
    die "no cpanfile and no perl.lock in $root\n"
        unless $use_lock || -f "$root/cpanfile";

    remove_tree($tmp, $old);
    make_path($tmp);

    my ($locked, $installed);
    my $ok = eval {
        if ($use_lock) {
            $locked = PerlLock::Lock->read_lock($self->lock_path);
            PerlLock::Install->install_locked(
                local  => $tmp,
                dists  => $locked,
                runner => $self->{runner},
                cpanm  => $self->{cpanm},
                mirror => $self->{mirror},
            );
        }
        else {
            my @cmd = (($self->{cpanm} || 'cpanm'), '--notest',
                       '-L', $tmp, '--installdeps', $root);
            $self->{runner}->(@cmd) == 0 or die "cpanm failed\n";
        }

        $installed = PerlLock::Lock->read_installs($tmp);

        if ($use_lock) {
            for my $name (sort keys %$installed) {
                my $want = $locked->{$name}
                    or die "installed $name is not in perl.lock\n";
                die "pathname mismatch for $name: got $installed->{$name}{pathname}, "
                  . "locked $want->{pathname}\n"
                    if $installed->{$name}{pathname} ne $want->{pathname};
            }
        }
        1;
    };
    unless ($ok) {
        my $e = $@ || "install failed\n";
        remove_tree($tmp);
        die $e;
    }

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

    PerlLock::Lock->write_lock($self->lock_path, $installed) unless $use_lock;
    return $installed;
}

1;
