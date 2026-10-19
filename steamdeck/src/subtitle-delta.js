const { createHash, randomUUID } = require('crypto');
const { createReadStream } = require('fs');
const { open, unlink } = require('fs/promises');

async function digest(path) {
  const hash = createHash('sha256');
  for await (const block of createReadStream(path)) hash.update(block);
  return hash.digest('hex');
}

async function apply(plan, path, baseSize) {
  if (!Number.isSafeInteger(plan.size) || plan.size <= 0 || !/^[a-f0-9]{64}$/.test(plan.sha256)) throw new Error('Atualização inválida');
  if (!plan.operations.length) {
    if (plan.sha256 !== plan.base_sha256 || plan.size !== baseSize) throw new Error('Versão local incompatível');
    return null;
  }
  const staged = `${path}.subtitle-${randomUUID()}`;
  let source, output, complete = false;
  try {
    source = await open(path, 'r'); output = await open(staged, 'wx');
    const hash = createHash('sha256'); let written = 0;
    const append = async (block) => {
      written += block.length;
      if (written > plan.size) throw new Error('Tamanho de atualização inválido');
      hash.update(block);
      await output.writeFile(block);
    };
    for (const operation of plan.operations) {
      if (operation.copy) {
        const [offset, length] = operation.copy;
        if (operation.data != null || operation.copy.length !== 2 || !Number.isSafeInteger(offset) || !Number.isSafeInteger(length) || offset < 0 || length <= 0 || length > baseSize - offset) throw new Error('Intervalo de atualização inválido');
        let copied = 0;
        while (copied < length) {
          const buffer = Buffer.allocUnsafe(Math.min(length - copied, 1048576));
          const { bytesRead } = await source.read(buffer, 0, buffer.length, offset + copied);
          if (!bytesRead) throw new Error('Arquivo local incompleto');
          await append(buffer.subarray(0, bytesRead)); copied += bytesRead;
        }
      } else if (typeof operation.data === 'string') await append(Buffer.from(operation.data, 'base64'));
      else throw new Error('Operação inválida');
    }
    if (written !== plan.size || hash.digest('hex') !== plan.sha256) throw new Error('Hash da atualização inválido');
    await output.sync(); complete = true;
    return staged;
  } finally {
    await source?.close(); await output?.close();
    if (!complete) await unlink(staged).catch(() => {});
  }
}
module.exports = { digest, apply };
