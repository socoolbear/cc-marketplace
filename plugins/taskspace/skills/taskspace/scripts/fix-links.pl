#!/usr/bin/perl
# fix-links.pl — 태스크 폴더를 옮긴 뒤 그 태스크 md 의 태스크 밖 상대 링크를 새 위치 기준으로 고친다. taskspace.sh 가 부른다.
#
#   move   <ROOT> <새 자리> <옛 자리>   방금 옮긴 태스크. 옛 자리에서 열리던 링크만 고친다. 고친 파일을 한 줄씩 출력
#   broken <ROOT>                       달 폴더 태스크의 md 가운데 고칠 링크가 있는 파일을 한 줄씩 출력 (쓰지 않음)
#   heal   <ROOT> <파일>...             그 파일들의 끊긴 링크 가운데 대상을 찾을 수 있는 것을 고친다. 고친 파일을 한 줄씩 출력
#   incoming <ROOT> <꼭대기>            옮기지 않은 문서에서, 옮긴 태스크를 가리키다 끊긴 링크를 '<파일>:<줄>␟<링크>␟<새 링크>' 로 출력 (쓰지 않음)
#
# 자리와 파일은 ROOT 기준 경로다. 보는 md 는 태스크 폴더 바로 아래와 _docs/ 바로 아래뿐이다 (repo worktree · attachments/ 는 보지 않는다). incoming 만 추적하는 다른 폴더의 md 도 본다.
# 고치는 것은 '../' 로 시작하는 [글자](경로) · [이름]: 경로 · <a href="경로"> 뿐이고, 코드 블록 (들여쓴 것 포함) · 백틱 · HTML 주석 · \[ 로
# 시작한 것은 건드리지 않는다. 링크인지 애매하면 그대로 둔다. 대상이 실재할 때만 고친다.
use strict;
use warnings;
use Cwd qw(abs_path);

my $MONTH = qr/[0-9]{4}-(?:0[1-9]|1[0-2])/;
my $DOCS  = '_docs';
my $SEP   = "\037";

my ($mode, $root_arg, @args) = @ARGV;
die "사용법: fix-links.pl move|broken|heal|incoming <ROOT> ...\n" unless defined $root_arg;
my $root = abs_path($root_arg);
die "ROOT 가 없습니다: $root_arg\n" unless defined $root && -d $root;

# 상대 링크를 폴더 기준으로 글자로만 풀어 절대 경로로 (%20 같은 표기는 푼다)
sub resolve_link {
    my ($dir, $link) = @_;
    my @parts = grep { $_ ne '' } split m{/}, $dir;

    for my $part (split m{/}, $link) {
        next if $part eq '' || $part eq '.';
        if ($part eq '..') { pop @parts; next; }
        push @parts, decode_part($part);
    }

    return '/' . join '/', @parts;
}

# 폴더에서 대상으로 가는 상대 경로
sub relative_path {
    my ($dir, $target) = @_;
    my @from = grep { $_ ne '' } split m{/}, $dir;
    my @to   = grep { $_ ne '' } split m{/}, $target;

    while (@from && @to && $from[0] eq $to[0]) { shift @from; shift @to; }

    my $path = join '/', ('..') x @from, @to;
    return $path eq '' ? '.' : $path;
}

sub decode_part {
    my ($part) = @_;
    $part =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
    return $part;
}

# 새 상대 경로를 원래 링크와 같은 표기로. 뒤쪽의 같은 조각은 원래 글자를 그대로 쓰고, 새로 생긴 조각은 링크를 끊는 글자만 % 로 적는다
sub render_link {
    my ($dir, $target, $link) = @_;
    my @parts = split m{/}, relative_path($dir, $target);
    my @written = grep { $_ ne '' && $_ ne '.' } split m{/}, $link;
    my @kept;

    while (@parts && @written && $parts[-1] ne '..' && decode_part($written[-1]) eq $parts[-1]) {
        unshift @kept, pop @written;
        pop @parts;
    }

    s/([%\s()<>#?])/sprintf '%%%02X', ord $1/ge for @parts;
    return join('/', @parts, @kept) . ($link =~ m{/$} ? '/' : '');
}

sub has_generated_mark {
    my ($file) = @_;
    open my $handle, '<', $file or return 0;
    my @head = map { scalar <$handle> // '' } 1 .. 3;
    close $handle;
    return $head[0] eq "# 태스크 색인\n" && index($head[2], '<!-- 생성 파일 — `taskspace.sh index`') == 0;
}

# 옛 색인 (tasks/INDEX.md) 을 가리키면 새 색인. 새 자리에 사용자가 쓴 INDEX.md 가 있으면 옛 색인이 남으므로 그대로 둔다
sub moved_index {
    my ($path) = @_;
    return undef unless $path eq "$root/tasks/INDEX.md";
    return undef if -e "$root/INDEX.md" && !has_generated_mark("$root/INDEX.md");
    return undef if -e $path && !has_generated_mark($path);
    return undef unless -e "$root/INDEX.md" || -e $path;
    return "$root/INDEX.md";
}

# ID 마다 지금 자리 (notes.md 가 있는 폴더)
my %places;

sub load_places {
    for my $notes (glob_paths("$root/tasks", 1), glob_paths("$root/archive", 1), glob_paths("$root/archive", 2)) {
        my ($dir, $id) = $notes =~ m{^(.*/([^/]+))/notes\.md$};
        push @{ $places{$id} }, $dir;
    }
}

# <폴더>/*/notes.md (깊이 1) · <폴더>/<달>/*/notes.md (깊이 2)
sub glob_paths {
    my ($dir, $depth) = @_;
    my @dirs = $depth == 1 ? ($dir) : map { "$dir/$_" } grep { /^$MONTH$/ } list_dir($dir);
    my @found;

    for my $parent (@dirs) {
        push @found, grep { -f } map { "$parent/$_/notes.md" } list_dir($parent);
    }

    return @found;
}

sub list_dir {
    my ($dir) = @_;
    opendir my $handle, $dir or return ();
    my @names = sort grep { !/^\.\.?$/ } readdir $handle;
    closedir $handle;
    return @names;
}

# 태스크를 가리키는 경로를 ID 로 찾은 지금 자리로 바꾼다. 자리가 둘이거나 대상이 없으면 undef
sub current_target {
    my ($path) = @_;
    return undef unless $path =~ m{^\Q$root\E/(?:tasks|archive(?:/$MONTH)?)/([^/]+)(/.*)?$};
    my ($id, $rest) = ($1, $2 // '');
    my $dirs = $places{$id};

    return undef unless $dirs && @$dirs == 1;
    my $target = $dirs->[0] . $rest;
    return -e $target ? $target : undef;
}

# 문서 자리 두 곳의 md (심링크 제외). 인자는 ROOT 기준 태스크 폴더
sub task_docs {
    my ($task) = @_;
    my @files;

    for my $dir ($task, "$task/$DOCS") {
        push @files, map { "$dir/$_" } grep { /\.md$/ && -f "$root/$dir/$_" && !-l "$root/$dir/$_" } list_dir("$root/$dir");
    }

    return @files;
}

sub month_task_docs {
    my @files;

    for my $notes (glob_paths("$root/archive", 2)) {
        my ($task) = $notes =~ m{^\Q$root\E/(.*)/notes\.md$};
        push @files, task_docs($task);
    }

    return @files;
}

# 앞 공백의 폭 (탭은 네 칸 자리까지)
sub indent_width {
    my ($line) = @_;
    my $width = 0;

    for my $char (split //, ($line =~ /^([ \t]*)/)[0]) {
        $width += $char eq "\t" ? 4 - $width % 4 : 1;
    }

    return $width;
}

# 파일을 [시작 줄, 본문, 링크를 볼지] 덩어리로 나눈다. 코드 블록 (울타리 · 들여쓰기) 과 여러 줄 HTML 주석은 보지 않는 덩어리다.
# 여러 줄에 걸친 백틱을 알아보게 이어진 줄은 한 덩어리로 묶고, 목록 항목 · 제목 · 표 줄에서 끊는다
sub split_blocks {
    my ($handle) = @_;
    my (@blocks, @items, $fence, $comment);
    my ($open, $blank, $code) = (0, 1, 0);

    while (my $line = <$handle>) {
        my $skip = sub { push @blocks, [$., $line, 0]; $open = 0; };

        if (defined $fence) {
            my ($char, $length) = (substr($fence, 0, 1), length $fence);
            undef $fence if $line =~ /^[\s>]*\Q$char\E{$length,}\s*$/;
            $skip->();
            next;
        }

        if ($comment) {
            $comment = 0 if $line =~ /-->/;
            $skip->();
            next;
        }

        if ($line !~ /\S/) {
            $skip->();
            $blank = 1;
            next;
        }

        my $indent = indent_width($line);
        my $is_item = $line =~ /^[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]/;
        if ($blank || $is_item) { pop @items while @items && $indent < $items[-1]; }

        if (($blank || $code) && $indent >= (@items ? $items[-1] : 0) + 4) {
            $skip->();
            ($blank, $code) = (0, 1);
            next;
        }

        ($blank, $code) = (0, 0);

        if ($line =~ /^[\s>]*(?:(?:[-*+]|\d+[.)])\s+)*(`{3,}(?=[^`]*$)|~{3,})/) {
            $fence = $1;
            $skip->();
            next;
        }

        if ($is_item) {
            my ($marker) = $line =~ /^([ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+)/;
            push @items, length($marker) + $indent - length(($line =~ /^([ \t]*)/)[0]);
        }

        $open = 0 if $is_item || $line =~ /^\s*(?:#|\||>)/;
        if ($open) { $blocks[-1][1] .= $line; } else { push @blocks, [$., $line, 1]; }
        $open = $line =~ /^\s*(?:#|\|)/ ? 0 : 1;

        # 닫히지 않은 주석이 시작되면 닫힐 때까지 보지 않는다 (백틱 안의 것은 주석이 아니다)
        (my $plain = $blocks[-1][1]) =~ s/(?<!`)(`+)(?!`).*?(?<!`)\1(?!`)//gs;
        $plain =~ s/<!--.*?-->//gs;
        $comment = 1 if $plain =~ /<!--/;
    }

    return @blocks;
}

# 링크마다 <고치는 함수>(경로, 줄 번호) 를 부르고, 돌려준 경로로 바꾼 본문과 바꾼 수를 낸다.
# 보는 꼴은 [글자](경로) · [이름]: 경로 · <a href="경로"> 셋이고, 코드 · 백틱 · 주석 · \[ 로 시작한 것은 그대로 둔다
sub rewrite {
    my ($file, $change) = @_;
    my ($text, $count) = ('', 0);

    open my $handle, '<:raw', $file or return (undef, 0);
    my @blocks = split_blocks($handle);
    close $handle;

    for my $block (@blocks) {
        my ($first, $body, $visible) = @$block;

        if (!$visible) {
            $text .= $body;
            next;
        }

        my $depth = 0;
        my $replace = sub {
            my ($link, $at) = @_;
            my ($path, $tail) = $link =~ /^([^#?]*)(.*)$/s;
            my $number = $first + (substr($body, 0, $at) =~ tr/\n//);
            my $new = $path eq '' ? undef : $change->($path, $number);
            return $link unless defined $new && $new ne $path;
            $count++;
            return "$new$tail";
        };

        pos($body) = 0;
        while (pos($body) < length $body) {
            my $at = pos $body;

            if ($body =~ /\G(`+)/gc) {
                my $ticks = $1;
                $text .= $body =~ /\G(.*?(?<!`)\Q$ticks\E(?!`))/gcs ? "$ticks$1" : $ticks;
            } elsif ($body =~ /\G(<!--.*?(?:-->|\z))/gcs) {
                $text .= $1;
            } elsif ($body =~ /\G(\\[[:punct:]])/gc) {
                $text .= $1;
            } elsif ($depth == 0 && ($at == 0 || substr($body, $at - 1, 1) eq "\n")
                && $body =~ /\G([ ]{0,3}\[(?!\^)(?:[^\[\]\\\n]|\\.)+\]:[ \t]*<?)([^\s<>]+)(?=>?[ \t]*(?:"[^"\n]*"|'[^'\n]*'|\([^()\n]*\))?[ \t]*\r?(?:\n|\z))/gc) {
                my ($open, $link) = ($1, $2);
                $text .= $open . $replace->($link, $at);
            } elsif ($body =~ /\G(<a\s(?:[^<>]*?\s)?href\s*=\s*(["']))([^"'<>&]*)(?=\2[^<>]*>)/gci) {
                my ($open, $link) = ($1, $3);
                $text .= $open . $replace->($link, $at);
            } elsif ($body =~ m{\G(</?[A-Za-z][^<>]*>)}gc) {
                $text .= $1;
            } elsif ($body =~ /\G\[/gc) {
                $depth++;
                $text .= '[';
            } elsif ($depth && $body =~ /\G(\]\([ \t]*<)([^<>\n]+)(?=>(?:\s+(?:"[^"]*"|'[^']*'|\([^()]*\)))?\s*\))/gc) {
                my ($open, $link) = ($1, $2);
                $depth--;
                $text .= $open . $replace->($link, $at);
            } elsif ($depth && $body =~ /\G(\]\([ \t]*)((?:[^()<>\s\\]|\([^()<>\s\\]*\))+)(?=(?:\s+(?:"[^"]*"|'[^']*'|\([^()]*\)))?\s*\))/gc) {
                my ($open, $link) = ($1, $2);
                $depth--;
                $text .= $open . $replace->($link, $at);
            } elsif ($body =~ /\G\]/gc) {
                $depth-- if $depth;
                $text .= ']';
            } elsif ($body =~ /\G([^`<\\\[\]\n]+|.)/gcs) {
                $text .= $1;
            }
        }
    }

    return ($text, $count);
}

sub write_file {
    my ($file, $text) = @_;
    my $permissions = (stat $file)[2] & 07777;
    my $temporary = "$file.fix-links.tmp.$$";

    open my $handle, '>:raw', $temporary or die "쓸 수 없습니다: $file\n";
    print {$handle} $text or die "쓸 수 없습니다: $file\n";
    close $handle or die "쓸 수 없습니다: $file\n";
    chmod $permissions, $temporary;
    rename $temporary, $file or die "쓸 수 없습니다: $file\n";
}

sub parent_dir {
    my ($path) = @_;
    $path =~ s{/[^/]*$}{};
    return $path;
}

# 방금 옮긴 태스크 — 옛 자리에서 열리던 대상을 새 자리에서 다시 가리킨다
sub move_change {
    my ($file, $new_task, $old_task) = @_;
    my $new_dir = parent_dir("$root/$file");
    my $old_dir = "$root/$old_task" . substr $new_dir, length "$root/$new_task";

    return sub {
        my ($link) = @_;
        return undef unless $link =~ m{^\.\./};
        my $target = resolve_link($old_dir, $link);

        if ("$target/" =~ m{^\Q$root/$old_task\E/}) {
            $target = "$root/$new_task" . substr $target, length "$root/$old_task";
        } else {
            $target = moved_index($target) // $target;
        }

        return undef unless -e $target || defined moved_index("$root/tasks/INDEX.md") && $target eq "$root/INDEX.md";
        return undef if resolve_link($new_dir, $link) eq $target;
        return render_link($new_dir, $target, $link);
    };
}

# 달 폴더 태스크의 끊긴 링크 — 지금 자리와 옛 자리 (archive/<ID>) 에서 풀어 보고, 태스크를 가리키면 지금 자리로 잇는다
sub heal_change {
    my ($file) = @_;
    my $dir = parent_dir("$root/$file");
    (my $old_dir = $dir) =~ s{^(\Q$root\E/archive)/$MONTH/}{$1/};

    return sub {
        my ($link) = @_;
        return undef unless $link =~ m{^\.\./};
        my $current = resolve_link($dir, $link);
        return undef if -e $current && !defined moved_index($current);

        for my $base ($dir, $old_dir) {
            my $path = resolve_link($base, $link);
            my $target = moved_index($path) // (-e $path ? $path : current_target($path));
            return render_link($dir, $target, $link) if defined $target;
        }

        return undef;
    };
}

if ($mode eq 'move') {
    my ($new_task, $old_task) = @args;

    for my $file (task_docs($new_task)) {
        my ($text, $count) = rewrite("$root/$file", move_change($file, $new_task, $old_task));
        next unless $count;
        write_file("$root/$file", $text);
        print "$file\n";
    }
} elsif ($mode eq 'broken' || $mode eq 'heal') {
    load_places();

    for my $file ($mode eq 'broken' ? month_task_docs() : @args) {
        my ($text, $count) = rewrite("$root/$file", heal_change($file));
        next unless $count;
        write_file("$root/$file", $text) if $mode eq 'heal';
        print "$file\n";
    }
} elsif ($mode eq 'incoming') {
    load_places();
    my $top = abs_path($args[0] // $root) // $root;
    my @files = map { task_docs("tasks/$_") } list_dir("$root/tasks");
    my @dirs = ("$root/tasks", $root);

    while ($dirs[-1] ne $top && index("$dirs[-1]/", "$top/") == 0) { push @dirs, parent_dir($dirs[-1]); }

    my @paths = map { "$root/$_" } @files;
    for my $dir (@dirs) {
        push @paths, map { "$dir/$_" } grep { /\.md$/ && -f "$dir/$_" } list_dir($dir);
    }

    # 워크스페이스의 다른 폴더 (docs/ 등) 에서 추적하는 문서. tasks/ · archive/ 는 위에서 따로 본다
    if (open(my $git, '-|', 'git', '-C', $root, 'ls-files', '-z', '--', '*.md', ':(exclude)tasks', ':(exclude)archive')) {
        local $/ = "\0";
        while (my $file = <$git>) {
            chomp $file;
            push @paths, "$root/$file" if index($file, '/') > 0 && -f "$root/$file";
        }
        close $git;
    }

    for my $path (@paths) {
        my $dir = parent_dir($path);
        rewrite($path, sub {
            my ($link, $number) = @_;
            return undef if $link =~ m{^(?:[A-Za-z][A-Za-z0-9+.-]*:|/|~)};
            my $old = resolve_link($dir, $link);
            return undef if -e $old;
            my $target = current_target($old) // return undef;
            print join($SEP, relative_path($top, $path) . ":$number", $link, render_link($dir, $target, $link)), "\n";
            return undef;
        });
    }
} else {
    die "알 수 없는 방식: $mode\n";
}
