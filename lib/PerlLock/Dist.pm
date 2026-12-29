package PerlLock::Dist;
use strict;
use warnings;
use Archive::Tar ();
use Cwd ();
use File::Basename ();
use File::Find ();
use File::Path qw(make_path);
use File::Spec ();
use File::Temp ();
use JSON::PP ();
use PerlLock ();
use PerlLock::CPANfile;

my $JSON = JSON::PP->new->utf8->canonical->pretty;
my @SKIP = (qr{(?:^|/)\.}, qr{\.(?:tmp|bak|swp)\z}, qr{~\z});
my @TOP  = qw(Changes README README.md README.pod LICENSE COPYING cpanfile);

sub _slurp {
    my ($p) = @_;
    open my $fh, '<', $p or die "Cannot read $p: $!\n";
    binmode $fh;
    local $/;
    my $s = <$fh>;
    close $fh;
    return defined $s ? $s : '';
}

sub dist_name  { (my $n = $_[0]) =~ s/::/-/g; return $n }
sub module_file { (my $n = $_[0]) =~ s{::}{/}g; return "lib/$n.pm" }

sub init {
    my ($class, $root, %o) = @_;
    die "dist.json already exists in $root\n" if -f "$root/dist.json";
    my $name = $o{name};
    unless (defined $name) {
        my @top = sort map {
            my $base = File::Basename::basename($_);
            $base =~ s/\.pm\z//;
            $base;
        } glob("$root/lib/*.pm");
        die "cannot guess the main module; use --name\n" unless @top == 1;
        $name = $top[0];
    }
    die "invalid module name '$name'\n" unless $name =~ /\A[A-Za-z_]\w*(?:::\w+)*\z/;
    die module_file($name) . " not found\n" unless -f "$root/" . module_file($name);

    my @exe = sort map { 'bin/' . File::Basename::basename($_) } grep { -f $_ } glob("$root/bin/*");
    my $cfg = {
        name       => $name,
        author     => ['Your Name <you@example.com>'],
        license    => 'perl_5',
        min_perl   => '5.014',
        repository => '',
        exe_files  => \@exe,
        exclude    => [],
        prereqs    => {},
    };
    open my $fh, '>', "$root/dist.json" or die "Cannot write dist.json: $!\n";
    print {$fh} $JSON->encode($cfg);
    close $fh or die "Cannot close dist.json: $!\n";
    return $cfg;
}

sub load_config {
    my ($class, $root) = @_;
    my $file = "$root/dist.json";
    die "dist.json not found; run 'perllock dist --init'\n" unless -f $file;
    my $cfg = eval { $JSON->decode(_slurp($file)) } or die "invalid dist.json: $@";
    die "dist.json: invalid module name\n"
        unless defined $cfg->{name} && $cfg->{name} =~ /\A[A-Za-z_]\w*(?:::\w+)*\z/;
    die "dist.json: author must be a non-empty list\n"
        unless ref $cfg->{author} eq 'ARRAY' && @{ $cfg->{author} };
    die "dist.json: author is still the placeholder; edit it\n"
        if grep { /Your Name/ } @{ $cfg->{author} };
    $cfg->{license}   = 'perl_5' unless defined $cfg->{license} && length $cfg->{license};
    $cfg->{exe_files} ||= [];
    $cfg->{exclude}   ||= [];
    $cfg->{prereqs}   ||= {};
    return $cfg;
}

sub metadata {
    my ($class, $root, $cfg) = @_;
    my $mfile = module_file($cfg->{name});
    my $src   = _slurp("$root/$mfile");

    $src =~ /^\s*(?:our\s+)?\$VERSION\s*=\s*['"]?(v?[\d._]+)['"]?\s*;/m
        or die "no \$VERSION found in $mfile\n";
    my $version = $1;

    my $name_re = quotemeta $cfg->{name};
    $src =~ /^=head1\s+NAME\s*\n+\s*$name_re\s+-\s+(.+?)\s*$/m
        or die "no abstract found in $mfile; add '=head1 NAME' with '$cfg->{name} - description'\n";
    my $abstract = $1;

    my %pre;
    if (-f "$root/cpanfile") {
        my $cf = PerlLock::CPANfile->parse_file("$root/cpanfile");
        for my $phase (keys %{ $cf->{reqs} }) {
            for my $rel (keys %{ $cf->{reqs}{$phase} }) {
                my $h = $cf->{reqs}{$phase}{$rel};
                $pre{$phase}{$rel}{$_} = "$h->{$_}" for keys %$h;
            }
        }
    }
    for my $phase (keys %{ $cfg->{prereqs} }) {
        for my $rel (keys %{ $cfg->{prereqs}{$phase} }) {
            my $h = $cfg->{prereqs}{$phase}{$rel};
            $pre{$phase}{$rel}{$_} = "$h->{$_}" for keys %$h;
        }
    }
    $pre{runtime}{requires}{perl} = "$cfg->{min_perl}"
        if defined $cfg->{min_perl} && !exists $pre{runtime}{requires}{perl};
    $pre{configure}{requires}{'ExtUtils::MakeMaker'} = '0'
        unless exists $pre{configure}{requires}{'ExtUtils::MakeMaker'};
    $pre{test}{requires}{'Test::More'} = '0'
        if glob("$root/t/*.t") && !exists $pre{test}{requires}{'Test::More'};

    return { version => $version, abstract => $abstract, prereqs => \%pre };
}

sub _collect {
    my ($class, $root, $cfg) = @_;
    my @excl = (@SKIP, map { qr/$_/ } @{ $cfg->{exclude} });
    my %f;
    my $add = sub {
        my ($rel, $mode) = @_;
        return if grep { $rel =~ $_ } @excl;
        $f{$rel} = { data => _slurp("$root/$rel"), mode => $mode };
    };
    for my $dir (qw(lib t)) {
        next unless -d "$root/$dir";
        File::Find::find({ no_chdir => 1, wanted => sub {
            return unless -f $File::Find::name;
            (my $rel = File::Spec->abs2rel($File::Find::name, $root)) =~ s{\\}{/}g;
            $add->($rel, 0644);
        } }, "$root/$dir");
    }
    for my $exe (@{ $cfg->{exe_files} }) {
        die "exe_files: $exe not found\n" unless -f "$root/$exe";
        $add->($exe, 0755);
    }
    for my $top (@TOP) { $add->($top, 0644) if -f "$root/$top" }
    die module_file($cfg->{name}) . " is missing from the distribution\n"
        unless $f{ module_file($cfg->{name}) };
    return \%f;
}

sub _q { my ($s) = @_; $s =~ s/(['\\])/\\$1/g; return "'$s'" }

sub _dump {
    my ($d, $ind) = @_;
    if (ref $d eq 'HASH') {
        return '{}' unless %$d;
        my $s = "{\n";
        $s .= "$ind    " . _q($_) . ' => ' . _dump($d->{$_}, "$ind    ") . ",\n" for sort keys %$d;
        return $s . "$ind}";
    }
    return _q($d);
}

sub _mm_version {
    my ($spec) = @_;
    return '0' unless defined $spec;
    return $1 if $spec =~ /(?:^|,)\s*>=\s*(v?[\d._]+)/;
    return $spec if $spec =~ /\A\s*(v?[\d._]+)\s*\z/;
    return '0';
}

sub makefile_pl {
    my ($class, $cfg, $meta) = @_;
    my $pre = $meta->{prereqs};
    my %mm = map { $_ => {} } qw(runtime build test configure);
    for my $phase (keys %mm) {
        my $h = $pre->{$phase}{requires} || {};
        $mm{$phase}{$_} = _mm_version($h->{$_}) for grep { $_ ne 'perl' } keys %$h;
    }
    my %extra;
    for my $phase (keys %$pre) {
        for my $rel (keys %{ $pre->{$phase} }) {
            next if $rel eq 'requires' && $phase ne 'develop';
            $extra{prereqs}{$phase}{$rel} = $pre->{$phase}{$rel};
        }
    }
    $extra{'meta-spec'} = { version => 2 };
    $extra{resources}{repository} = { type => 'git', url => $cfg->{repository} }
        if defined $cfg->{repository} && length $cfg->{repository};

    my $lic = $cfg->{license} eq 'perl_5' ? 'perl' : $cfg->{license};
    my $minperl = $pre->{runtime}{requires}{perl};

    my $out = "use strict;\nuse warnings;\nuse ExtUtils::MakeMaker;\n\nWriteMakefile(\n";
    $out .= '    NAME => ' . _q($cfg->{name}) . ",\n";
    $out .= '    VERSION_FROM => ' . _q(module_file($cfg->{name})) . ",\n";
    $out .= '    ABSTRACT_FROM => ' . _q(module_file($cfg->{name})) . ",\n";
    $out .= '    AUTHOR => ' . _q(join ', ', @{ $cfg->{author} }) . ",\n";
    $out .= '    LICENSE => ' . _q($lic) . ",\n";
    $out .= '    MIN_PERL_VERSION => ' . _q(_mm_version($minperl)) . ",\n" if defined $minperl;
    $out .= '    EXE_FILES => [' . join(', ', map { _q($_) } @{ $cfg->{exe_files} }) . "],\n";
    $out .= '    PREREQ_PM => ' . _dump($mm{runtime}, '    ') . ",\n";
    $out .= '    BUILD_REQUIRES => ' . _dump($mm{build}, '    ') . ",\n";
    $out .= '    TEST_REQUIRES => ' . _dump($mm{test}, '    ') . ",\n";
    $out .= '    CONFIGURE_REQUIRES => ' . _dump($mm{configure}, '    ') . ",\n";
    $out .= '    META_MERGE => ' . _dump(\%extra, '    ') . ",\n";
    $out .= "    test => { TESTS => 't/*.t' },\n);\n";
    return $out;
}

sub meta_json {
    my ($class, $cfg, $meta) = @_;
    my $m = {
        name           => dist_name($cfg->{name}),
        version        => "$meta->{version}",
        abstract       => $meta->{abstract},
        author         => $cfg->{author},
        license        => [ $cfg->{license} ],
        dynamic_config => 0,
        release_status => ($meta->{version} =~ /_/ ? 'testing' : 'stable'),
        generated_by   => "PerlLock version $PerlLock::VERSION",
        'meta-spec'    => { version => 2, url => 'https://metacpan.org/pod/CPAN::Meta::Spec' },
        prereqs        => $meta->{prereqs},
    };
    $m->{resources}{repository} = { type => 'git', url => $cfg->{repository} }
        if defined $cfg->{repository} && length $cfg->{repository};
    return $JSON->encode($m);
}

sub build {
    my ($class, $root, %o) = @_;
    my $cfg   = $class->load_config($root);
    my $meta  = $class->metadata($root, $cfg);
    my $files = $class->_collect($root, $cfg);

    $files->{'Makefile.PL'} = { data => $class->makefile_pl($cfg, $meta), mode => 0644 };
    $files->{'META.json'}   = { data => $class->meta_json($cfg, $meta),    mode => 0644 };
    my @list = sort(keys %$files, 'MANIFEST');
    $files->{MANIFEST} = { data => join('', map { "$_\n" } @list), mode => 0644 };

    my $prefix = dist_name($cfg->{name}) . "-$meta->{version}";
    my $mtime  = defined $o{mtime} ? $o{mtime}
               : defined $ENV{SOURCE_DATE_EPOCH} ? $ENV{SOURCE_DATE_EPOCH} : time;

    my $tar = Archive::Tar->new;
    for my $path (@list) {
        $tar->add_data("$prefix/$path", $files->{$path}{data}, {
            mode => $files->{$path}{mode}, mtime => $mtime,
            uid => 0, gid => 0, uname => '', gname => '',
        }) or die "tar: " . $tar->error . "\n";
    }

    my $outdir = defined $o{output} ? $o{output} : "$root/dist";
    make_path($outdir) unless -d $outdir;
    my $file = "$outdir/$prefix.tar.gz";
    my $tmp  = "$file.tmp";
    unlink $tmp;
    $tar->write($tmp, 9) or die "tar write failed: " . $tar->error . "\n";
    rename $tmp, $file or die "Cannot rename $tmp to $file: $!\n";

    my $back = Archive::Tar->new($file) or die "cannot re-read $file\n";
    my %have = map { $_ => 1 } $back->list_files;
    my @missing = grep { !$have{"$prefix/$_"} } @list;
    die "tarball is missing: @missing\n" if @missing;

    return { file => $file, name => dist_name($cfg->{name}), version => $meta->{version},
             prefix => $prefix, files => \@list };
}

sub run_make_test {
    my ($class, $file) = @_;
    my ($make) = grep { defined } map {
        my $m = $_;
        (grep { -x File::Spec->catfile($_, $m) } File::Spec->path) ? $m : undef;
    } qw(make gmake);
    die "make not found in PATH\n" unless $make;

    my $tmp = File::Temp::tempdir(CLEANUP => 1);
    my $cwd = Cwd::getcwd();
    chdir $tmp or die "Cannot chdir to $tmp: $!\n";
    my $ok = eval {
        Archive::Tar->extract_archive($file) or die "cannot extract $file\n";
        my ($first) = Archive::Tar->new($file)->list_files;
        my ($dir) = split m{/}, $first;
        chdir "$tmp/$dir" or die "Cannot chdir to $dir: $!\n";
        system($^X, 'Makefile.PL') == 0 or die "perl Makefile.PL failed\n";
        system($make) == 0          or die "make failed\n";
        system($make, 'test') == 0  or die "make test failed\n";
        1;
    };
    my $err = $@;
    chdir $cwd;
    die $err unless $ok;
    return 1;
}

1;
