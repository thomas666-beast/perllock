package PerlLock::Install;
use strict;
use warnings;
use File::Spec ();
use File::Temp ();

our $DEFAULT_MIRROR = 'https://cpan.metacpan.org';

sub build_index {
    my ($class, $dists) = @_;
    my (%seen, @rows);
    for my $name (sort keys %$dists) {
        my $d = $dists->{$name};
        for my $mod (sort keys %{ $d->{provides} || {} }) {
            next if $seen{$mod}++;
            my $v = defined $d->{provides}{$mod} ? $d->{provides}{$mod} : 'undef';
            push @rows, [ $mod, $v, $d->{pathname} ];
        }
    }
    @rows = sort { $a->[0] cmp $b->[0] } @rows;

    my $out = "File: 02packages.details.txt\n"
            . "Description: PerlLock generated index\n"
            . "Columns: package name, version, path\n"
            . "Intended-For: Automated fetch routines, namespace documentation.\n\n";
    $out .= sprintf("%s %s  %s\n", @$_) for @rows;
    return $out;
}

sub write_index {
    my ($class, $path, $dists) = @_;
    open my $fh, '>', $path or die "Cannot write $path: $!\n";
    print {$fh} $class->build_index($dists);
    close $fh or die "Cannot close $path: $!\n";
    return $path;
}

sub main_module {
    my ($class, $name, $info) = @_;
    (my $guess = $name) =~ s/-v?\d[\d._]*(?:-TRIAL)?\z//;
    $guess =~ s/-/::/g;
    my $provides = $info->{provides} || {};
    return $guess if exists $provides->{$guess};
    my ($first) = sort keys %$provides;
    return $first;
}

# cpanm accepts a URL, or a path that starts with "/" (treated as file://).
# A relative path is not understood, so make it absolute.
sub mirror_url {
    my ($class, $mirror) = @_;
    return $DEFAULT_MIRROR unless defined $mirror && length $mirror;
    return $mirror if $mirror =~ m{\A[a-z][a-z0-9+.-]*://}i;
    return File::Spec->rel2abs($mirror);
}

sub cpanm_command {
    my ($class, %o) = @_;
    die "local is required\n"     unless defined $o{local};
    die "index is required\n"     unless defined $o{index};
    die "targets are required\n"  unless $o{targets} && @{ $o{targets} };
    return (
        ($o{cpanm} || 'cpanm'),
        '--notest',
        '--reinstall',
        ($o{save_dists} ? ('--save-dists', $o{save_dists}) : ()),
        '-L', $o{local},
        '--mirror', $class->mirror_url($o{mirror}),
        '--mirror-only',
        '--mirror-index', $o{index},
        @{ $o{targets} },
    );
}

sub install_locked {
    my ($class, %o) = @_;
    my $dists = $o{dists} or die "dists are required\n";
    my $dir   = File::Temp::tempdir(CLEANUP => 1);
    my $index = $class->write_index("$dir/02packages.details.txt", $dists);

    my (@targets, @noprov);
    for my $name (sort keys %$dists) {
        my $m = $class->main_module($name, $dists->{$name});
        if (defined $m) { push @targets, $m } else { push @noprov, $name }
    }
    die "perl.lock lists no provided modules for: @noprov\n" if @noprov;

    my @cmd = $class->cpanm_command(%o, index => $index, targets => \@targets);

    my $run = $o{runner} || sub { system(@_) };
    my $rc  = $run->(@cmd);
    unless (defined $rc && $rc == 0) {
        my $why = !defined $rc ? 'no result'
                : $rc == -1    ? "could not run cpanm: $!"
                :                'exit ' . ($rc >> 8);
        die "cpanm failed ($why)\n";
    }
    return 1;
}

1;
