import { format, transports, createLogger } from 'winston';
import { sanitizeOperationalLogInfo } from '../../shared/operational-log';
import { lineFormat } from './log-format';

const logger = createLogger({
  level: process.env.LOG_LEVEL ?? 'info',
  defaultMeta: { service: 'tool-call-server' },
  format: format.combine(
    format(sanitizeOperationalLogInfo)(),
    lineFormat,
  ),
  transports: [new transports.Console()],
});

export default logger;
