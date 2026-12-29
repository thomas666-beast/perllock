package PerlLock::Outdated;
use strict;
use warnings;
use PerlLock::Lock;
use PerlLock::Install;
use PerlLock::Check;

my $ARCHIVE = qr/\.(?:tar\.gz|tgz|tar\.bz2|zip)/;

sub _short {
    my ($path) = @_;
    my @c = split m{/}, $path;
    return @c >= 4 ? join('/', @c[2 .. $#c]) : $path;
}

sub _version_of {
    my ($file) = @_;
    return $file =~ m{([^/]+?)-(v?\d[\d._]*)(?:-TRIAL)?$ARCHIVE\z} ? $2 : undef;
}

sub _dist_base {
    my ($name) = @_;
    (my $b = $name) =~ s/-v?\d[\d._]*(?:-TRIAL)?\z//;
    return $b;
}

sub default_capture {
    my (@cmd) = @_;
    open my $ph, '-|', @cmd or return '';
    local $/;
    my $out = <$ph>;
    close $ph;
    return defined $out ? $out : '';
}

sub latest_for {
    my ($class, $capture, $cpanm, $module) = @_;
    my $out = $capture->($cpanm, '--info', $module);
    my @m = $out =~ m{^\s*([A-Z0-9-]+/\S+$ARCHIVE)\s*$}mg;
    return $m[-1];
}

sub run {
    my ($class, %o) = @_;
    my $root = $o{root};
    die "perl.lock not found; run 'perllock install' first\n" unless -f "$root/perl.lock";
    my $lock    = PerlLock::Lock->read_lock("$root/perl.lock");
    my $capture = $o{capture} || \&default_capture;
    my $cpanm   = $o{cpanm}   || 'cpanm';

    my (@outdated, @unknown);
    for my $name (sort keys %$lock) {
        my $module = PerlLock::Install->main_module($name, $lock->{$name});
        my $latest = defined $module ? $class->latest_for($capture, $cpanm, $module) : undef;
        unless (defined $latest) { push @unknown, $name; next }

        my $current = _short($lock->{$name}{pathname});
        next if $latest eq $current;

        my ($lv, $cv) = (_version_of($latest), _version_of($current));
        my $newer = eval {
            defined $lv && defined $cv
                ? (PerlLock::Check::_ver($lv) > PerlLock::Check::_ver($cv))
                : 1;
        };
        $newer = 1 unless defined $newer;
        next unless $newer;

        push @outdated, {
            name   => $name,
            dist   => _dist_base($name),
            module => $module,
            locked => $cv,
            latest => $lv,
            path   => $latest,
        };
    }
    return { outdated => \@outdated, unknown => \@unknown };
}

1;
