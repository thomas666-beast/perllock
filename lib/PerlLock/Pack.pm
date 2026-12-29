package PerlLock::Pack;
use strict;
use warnings;
use Config;
use File::Find ();
use File::Spec ();
use File::Path ();
use File::Basename ();
use PerlLock::XS;

sub _slurp {
    my ($p) = @_;
    open my $fh, '<', $p or die "Cannot read $p: $!\n";
    binmode $fh;
    local $/;
    my $s = <$fh>;
    close $fh;
    return defined $s ? $s : '';
}

# In list context returns (\%modules, \%xs_info); in scalar context \%modules.
# Compiled (XS) modules, and the pure-Perl parts of their distributions, are
# never included in the modules.
sub collect_modules {
    my ($class, $dirs, %o) = @_;
    my (%mods, %paths, %xs, @unmatched);
    my $arch = $Config{archname};

    for my $dir (@$dirs) {
        die "not a directory: $dir\n" unless -d $dir;
        my @found;
        File::Find::find({
            no_chdir => 1,
            wanted   => sub {
                my $f = $File::Find::name;
                return unless -f $f;
                (my $rel = File::Spec->abs2rel($f, $dir)) =~ s{\\}{/}g;
                if ($f =~ /\.(?:so|bundle|dll|dylib|sl)\z/) {
                    if ($rel =~ m{(?:^|/)auto/(.+)/[^/]+\z}) { $xs{"$1.pm"} ||= $f }
                    else                                     { push @unmatched, $f }
                    return;
                }
                return unless $f =~ /\.pm\z/;
                return if $rel =~ m{\Aauto/} || index($rel, "$arch/") == 0;
                push @found, [ $rel, $f ];
            },
        }, $dir);
        for my $pair (sort { $a->[0] cmp $b->[0] } @found) {
            my ($rel, $file) = @$pair;
            next if exists $mods{$rel};
            $mods{$rel}  = _slurp($file);
            $paths{$rel} = $file;
        }
    }

    my (%children, @xs_rels);
    @xs_rels = sort keys %xs;
    for my $xrel (@xs_rels) {
        delete $mods{$xrel};
        delete $paths{$xrel};
        (my $pre = $xrel) =~ s/\.pm\z//;
        for my $rel (sort keys %mods) {
            next unless index($rel, "$pre/") == 0;
            $children{$rel} = 1;
            delete $mods{$rel};
            delete $paths{$rel};
        }
    }

    my $res = PerlLock::XS->classify(\%paths, inc => []);
    $res->{xs} = [ map { +{ file => $_, module => PerlLock::XS->module_name($_), library => $xs{$_} } } @xs_rels ];
    $res->{exclude}   = [ @xs_rels, sort keys %children ];
    $res->{children}  = [ sort keys %children ];
    $res->{unmatched} = [ sort @unmatched ];

    if ($o{strict_xs} && (@xs_rels || @unmatched)) {
        my $e = PerlLock::XS->explain($res, strict => 1)->{error};
        $e = '' unless defined $e;
        $e .= "Compiled files that are not tied to a module:\n"
            . join('', map { "  - $_\n" } @{ $res->{unmatched} }) if @unmatched;
        die $e;
    }
    return wantarray ? (\%mods, $res) : \%mods;
}

sub _only_pod {
    my ($lines) = @_;
    my $in = 0;
    for my $l (@$lines) {
        if ($in) { $in = 0 if $l =~ /^=cut\b/; next }
        next if $l =~ /^\s*$/;
        if ($l =~ /^=[a-zA-Z]/) { $in = ($l =~ /^=cut\b/) ? 0 : 1; next }
        return 0;
    }
    return 1;
}

sub strip_pod {
    my ($class, $src) = @_;
    my @lines = split /^/, $src;
    my (@out, $in_pod);
    my $prev_blank = 1;
    for my $i (0 .. $#lines) {
        my $l = $lines[$i];
        if ($in_pod) {
            if ($l =~ /^=cut\b/) {
                $in_pod = 0;
                push @out, '#line ' . ($i + 2) . "\n" if $i < $#lines;
                $prev_blank = 1;
            }
            next;
        }
        if ($prev_blank && $l =~ /^=[a-zA-Z]/) {
            if ($l =~ /^=cut\b/) { push @out, '#line ' . ($i + 2) . "\n" if $i < $#lines }
            else                 { $in_pod = 1 }
            next;
        }
        if ($l =~ /^__END__\s*$/) {
            last if _only_pod([ @lines[ $i + 1 .. $#lines ] ]);
            push @out, @lines[ $i .. $#lines ];
            last;
        }
        if ($l =~ /^__DATA__\s*$/) {
            push @out, @lines[ $i .. $#lines ];
            last;
        }
        push @out, $l;
        $prev_blank = ($l =~ /^\s*$/) ? 1 : 0;
    }
    return join '', @out;
}

sub find_deps {
    my ($class, $src) = @_;
    my %d;
    while ($src =~ /(?:^|[;{}\s])(?:use|require|no)\s+([A-Za-z_]\w*(?:::\w+)*)/mg) {
        $d{$1} = 1;
    }
    while ($src =~ /\buse\s+(?:parent|base)\b([^;]*);/g) {
        my $body = $1;
        while ($body =~ /([A-Za-z_]\w*(?:::\w+)*)/g) {
            $d{$1} = 1 unless $1 eq 'qw' || $1 eq 'norequire';
        }
    }
    return sort keys %d;
}

sub _rel { (my $r = "$_[0].pm") =~ s{::}{/}g; return $r }

sub shake {
    my ($class, $mods, $seed_src, $include) = @_;
    my (%seen, @queue);
    my $enqueue = sub {
        for my $m (@_) {
            my $r = _rel($m);
            next unless exists $mods->{$r} && !$seen{$r}++;
            push @queue, $r;
        }
    };
    $enqueue->($class->find_deps($seed_src));
    $enqueue->(@{ $include || [] });
    while (defined(my $r = shift @queue)) {
        $enqueue->($class->find_deps($mods->{$r}));
    }
    return { map { $_ => $mods->{$_} } keys %seen };
}

sub _delimiter {
    my ($class, $texts) = @_;
    my ($d, $n) = ('__PERLLOCK_EOF__', 0);
    $d = '__PERLLOCK_EOF_' . ++$n . '__' while grep { /^\Q$d\E$/m } @$texts;
    return $d;
}

sub _bytes { my $t = 0; $t += length $_ for @_; return $t }

sub pack_script {
    my ($class, %o) = @_;
    for my $k (qw(script output)) {
        die "$k is required\n" unless defined $o{$k};
    }
    my $src = _slurp($o{script});
    die "script is empty: $o{script}\n" unless length $src;

    my @lines = split /^/, $src;
    my $shebang = '';
    if ($lines[0] =~ /\A#!/) {
        $shebang = shift @lines;
        $shebang .= "\n" unless $shebang =~ /\n\z/;
    }
    for (@lines) { $_ = "\n" if /^\s*use\s+(?:FindBin|lib)\b[^;\n]*;\s*$/ }

    my ($mods, $xs) = $class->collect_modules($o{libs} || [], strict_xs => $o{strict_xs});
    my %stats = (modules_total => scalar keys %$mods, bytes_in => _bytes(values %$mods));

    my $notice   = PerlLock::XS->explain($xs);
    my @warnings = @{ $notice->{warnings} };
    push @warnings, "Compiled file ignored (not tied to a module): $_" for @{ $xs->{unmatched} };
    push @warnings, "Also left out (pure-Perl parts of XS modules, to avoid version mismatches): "
                  . join(', ', map { PerlLock::XS->module_name($_) } @{ $xs->{children} })
        if @{ $xs->{children} };
    $stats{warnings}   = \@warnings;
    $stats{xs_modules} = $notice->{external};

    if ($o{strip_pod}) {
        $mods->{$_} = $class->strip_pod($mods->{$_}) for keys %$mods;
    }
    $mods = $class->shake($mods, $src, $o{include}) if $o{shake};

    my @keys = sort keys %$mods;
    for my $k (@keys) {
        die "unsafe module path: $k\n" if $k =~ /['\\\n]/;
        $mods->{$k} .= "\n" unless $mods->{$k} =~ /\n\z/;
    }
    $stats{bytes_out} = _bytes(values %$mods);

    my $d    = $class->_delimiter([ values %$mods ]);
    my $name = File::Basename::basename($o{script});

    my $out = $shebang ne '' ? $shebang : "#!/usr/bin/env perl\n";
    $out .= sprintf("# Packed by PerlLock::Pack: %d modules\n", scalar @keys);
    $out .= PerlLock::XS->header_comment($xs);
    $out .= "BEGIN {\n    my %F;\n";
    for my $k (@keys) {
        $out .= "    \$F{'$k'} = <<'$d';\n#line 1 \"$k\"\n$mods->{$k}$d\n";
    }
    $out .= <<'HOOK';
    unshift @INC, sub {
        my ($self, $file) = @_;
        return unless exists $F{$file};
        open my $fh, '<', \$F{$file} or die "packed: cannot open $file: $!";
        return $fh;
    };
}
HOOK
    my $line = $shebang ne '' ? 2 : 1;
    $out .= qq{#line $line "$name"\n};
    $out .= join '', @lines;

    my $dir = File::Basename::dirname($o{output});
    File::Path::make_path($dir) unless -d $dir;
    my $tmp = "$o{output}.tmp";
    open my $fh, '>', $tmp or die "Cannot write $tmp: $!\n";
    binmode $fh;
    print {$fh} $out;
    close $fh or die "Cannot close $tmp: $!\n";
    chmod 0755, $tmp;
    rename $tmp, $o{output} or die "Cannot rename $tmp to $o{output}: $!\n";

    if ($o{check}) {
        local $ENV{PERL5LIB} = '';
        my $res = `"$^X" -c "$o{output}" 2>&1`;
        if ($? != 0) {
            unlink $o{output};
            die "packed file failed its syntax check:\n$res"
              . "Try again without --strip-pod or --shake.\n";
        }
    }
    return wantarray ? (scalar @keys, \%stats) : scalar @keys;
}

1;
