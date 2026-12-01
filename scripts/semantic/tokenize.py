import argparse, gzip, html, json, os, re, sys
from functools import lru_cache

@lru_cache()
def bytes_to_unicode():
    bs = list(range(ord("!"), ord("~")+1))+list(range(ord("¡"), ord("¬")+1))+list(range(ord("®"), ord("ÿ")+1))
    cs = bs[:]; n = 0
    for b in range(2**8):
        if b not in bs: bs.append(b); cs.append(2**8+n); n += 1
    return dict(zip(bs, [chr(c) for c in cs]))

def get_pairs(word):
    return set(zip(word, word[1:]))

class Tok:
    def __init__(self, path):
        merges = gzip.open(path).read().decode("utf-8").split('\n')[1:49152-256-2+1]
        merges = [tuple(m.split()) for m in merges]
        vocab = list(bytes_to_unicode().values())
        vocab = vocab + [v+'</w>' for v in vocab] + [''.join(m) for m in merges] + ['<|startoftext|>', '<|endoftext|>']
        self.encoder = dict(zip(vocab, range(len(vocab))))
        self.bpe_ranks = dict(zip(merges, range(len(merges))))
        self.byte_encoder = bytes_to_unicode()
        self.pat = re.compile(r"""<\|startoftext\|>|<\|endoftext\|>|'s|'t|'re|'ve|'m|'ll|'d|[a-z]+|[0-9]|[^\sa-z0-9]+""", re.IGNORECASE)
    def bpe(self, token):
        word = tuple(token[:-1]) + (token[-1] + '</w>',)
        pairs = get_pairs(word)
        if not pairs: return token+'</w>'
        while True:
            bigram = min(pairs, key=lambda p: self.bpe_ranks.get(p, float('inf')))
            if bigram not in self.bpe_ranks: break
            first, second = bigram; new_word = []; i = 0
            while i < len(word):
                try: j = word.index(first, i); new_word.extend(word[i:j]); i = j
                except ValueError: new_word.extend(word[i:]); break
                if word[i] == first and i < len(word)-1 and word[i+1] == second: new_word.append(first+second); i += 2
                else: new_word.append(word[i]); i += 1
            word = tuple(new_word)
            if len(word) == 1: break
            pairs = get_pairs(word)
        return ' '.join(word)
    def encode(self, text):
        text = re.sub(r'\s+', ' ', html.unescape(text)).strip().lower()
        ids = []
        for t in re.findall(self.pat, text):
            t = ''.join(self.byte_encoder[b] for b in t.encode('utf-8'))
            ids.extend(self.encoder[b] for b in self.bpe(t).split(' '))
        return ids
    def tokenize(self, text, n=77):
        ids = [self.encoder['<|startoftext|>']] + self.encode(text) + [self.encoder['<|endoftext|>']]
        ids = ids[:n]; ids[-1] = self.encoder['<|endoftext|>'] if len(ids) == n else ids[-1]
        return ids + [0]*(n-len(ids))


def main():
    ap = argparse.ArgumentParser(description="Stdlib-only CLIP BPE tokenizer (77 tokens).")
    ap.add_argument("--vocab", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "Models", "bpe_simple_vocab_16e6.txt.gz"))
    ap.add_argument("--check", action="store_true", help="print ids for 'a photo of a cat' (without padding)")
    ap.add_argument("--prompts", help="prompts.json (category -> [text])")
    ap.add_argument("--out", help="output tokens json (text -> 77 ids)")
    a = ap.parse_args()
    t = Tok(a.vocab)
    if a.check:
        ids = t.tokenize("a photo of a cat")
        n = ids.index(49407) + 1
        print(*ids[:n])
        return
    prompts = json.load(open(a.prompts))
    texts = sorted({p for ps in prompts.values() for p in ps})
    json.dump({p: t.tokenize(p) for p in texts}, open(a.out, "w"))

if __name__ == "__main__":
    main()
