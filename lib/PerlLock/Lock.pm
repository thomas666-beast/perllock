package PerlLock::Lock;
use strict;
use warnings;
use JSON::PP ();
use File::Find ();

$File::Find::dont_use_nlink = 1;

my $JSON = JSON::PP->new->utf8->canonical->pretty;
my @DEFAULT_PHASES = qw(configure build runtime test);

sub default_phases { return @DEFAULT_PHASES }

sub read_installs {
    my ($class, $local) = @_;
    my $base = "$local/lib/perl5";
    return {} unless -d $base;

    my @files;
    File::Find::find({
        no_chdir => 1,
        wanted   => sub {
            push @files, $File::Find::name
                if -f $_ && $File::Find::name =~ m{/\.meta/[^/]+/install\.json\z};
        },
    }, $base);

    my %dists;
    for my $file (sort @files) {
        open my $fh, '<', $file or die "Cannot open $file: $!\n";
        my $raw = do { local $/; <$fh> };
        close $fh;

        my $d = eval { $JSON->decode($raw) };
        die "Invalid JSON in $file: $@" unless $d;
        die "Missing pathname in $file\n" unless $d->{pathname};

        my $name = $d->{dist} || $d->{name} or die "Missing dist name in $file\n";
        my %provides = map { $_ => $d->{provides}{$_}{version} }
                       keys %{ $d->{provides} || {} };

        $dists{$name} = {
            pathname => $d->{pathname},
            version  => $d->{version},
            provides => \%provides,
        };
    }
    return \%dists;
}

sub write_lock {
    my ($class, $path, $dists, %o) = @_;
    my $data = { lock_version => 1, dists => $dists };
    $data->{phases} = [ sort @{ $o{phases} } ] if $o{phases};
    my $tmp = "$path.tmp";
    open my $fh, '>', $tmp or die "Cannot write $tmp: $!\n";
    print {$fh} $JSON->encode($data);
    close $fh or die "Cannot close $tmp: $!\n";
    rename $tmp, $path or die "Cannot rename $tmp to $path: $!\n";
    return 1;
}

sub _read_data {
    my ($class, $path) = @_;
    open my $fh, '<', $path or die "Cannot open $path: $!\n";
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $data = eval { $JSON->decode($raw) };
    die "Invalid lock file $path: $@" unless $data;
    die "Unsupported lock_version in $path\n"
        unless ($data->{lock_version} || 0) == 1;
    return $data;
}

sub read_lock {
    my ($class, $path) = @_;
    return $class->_read_data($path)->{dists};
}

sub read_phases {
    my ($class, $path) = @_;
    my $data = -f $path ? eval { $class->_read_data($path) } : undef;
    return [ @DEFAULT_PHASES ] unless $data && ref $data->{phases} eq 'ARRAY';
    return [ @{ $data->{phases} } ];
}

1;
