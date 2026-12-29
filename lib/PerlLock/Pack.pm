package PerlLock::Pack;
use strict;
use warnings;
use File::Find ();
use File::Spec ();
use File::Path ();
use File::Basename ();

sub _slurp {
    my ($p) = @_;
    open my $fh, '<', $p or die "Cannot read $p: $!\n";
    binmode $fh;
    local $/;
    my $s = <$fh>;
    close $fh;
    return defined $s ? $s : '';
}

sub collect_modules {
    my ($class, $dirs, %o) = @_;
    my (%mods, @xs);
    for my $dir (@$dirs) {
        die "not a directory: $dir\n" unless -d $dir;
        my @found;
        File::Find::find({
            no_chdir => 1,
            wanted   => sub {
                my $f = $File::Find::name;
                return unless -f $f;
                if ($f =~ /\.(?:so|bundle|dll|dylib|xs)\z/) { push @xs, $f; return }
                return unless $f =~ /\.pm\z/;
                (my $rel = File::Spec->abs2rel($f, $dir)) =~ s{\\}{/}g;
                push @found, [ $rel, $f ];
            },
        }, $dir);
        for my $pair (sort { $a->[0] cmp $b->[0] } @found) {
            my ($rel, $file) = @$pair;
            $mods{$rel} = _slurp($file) unless exists $mods{$rel};
        }
    }
    die "XS or compiled files cannot be packed:\n  " . join("\n  ", sort @xs) . "\n"
        if @xs && !$o{allow_xs};
    return \%mods;
}

sub _delimiter {
    my ($class, $texts) = @_;
    my ($d, $n) = ('__PERLLOCK_EOF__', 0);
    $d = '__PERLLOCK_EOF_' . ++$n . '__' while grep { /^\Q$d\E$/m } @$texts;
    return $d;
}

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

    my $mods = $class->collect_modules($o{libs} || [], allow_xs => $o{allow_xs});
    my @keys = sort keys %$mods;
    for my $k (@keys) {
        die "unsafe module path: $k\n" if $k =~ /['\\\n]/;
        $mods->{$k} .= "\n" unless $mods->{$k} =~ /\n\z/;
    }
    my $d    = $class->_delimiter([ values %$mods ]);
    my $name = File::Basename::basename($o{script});

    my $out = $shebang ne '' ? $shebang : "#!/usr/bin/env perl\n";
    $out .= sprintf("# Packed by PerlLock::Pack: %d modules\nBEGIN {\n    my %%F;\n", scalar @keys);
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
    return scalar @keys;
}

1;
