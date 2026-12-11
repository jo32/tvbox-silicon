# Private-script tools

`yingxia-encrypt.py` encrypts Python and JavaScript TVBox sources into Yingxia private scripts (`.yxpy`, `.yxjs`),
for people without the [Yingxia CLI](../yingxia-cli) (whose `yingxia encrypt` does the same).

```sh
python3 -m pip install cryptography
python3 yingxia-encrypt.py my_source.py      # writes my_source.yxpy
```

What private scripts are, their limits and their format: [Docs/PRIVATE_SCRIPTS.md](../../Docs/PRIVATE_SCRIPTS.md).
