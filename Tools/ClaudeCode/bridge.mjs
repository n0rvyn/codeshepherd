import { createInterface } from 'node:readline';
import { isAbsolute } from 'node:path';
import { getSessionMessages, listSessions, query } from '@anthropic-ai/claude-agent-sdk';

const executable = process.argv[2];
if (!executable || !isAbsolute(executable)) throw new Error('Expected the absolute path to Claude Code.');

const sessions = new Map();
const input = createInterface({ input: process.stdin, crlfDelay: Infinity });
const emit = (value) => process.stdout.write(`${JSON.stringify(value)}\n`);

function requireString(value, name) {
    if (typeof value !== 'string' || !value.trim()) throw new Error(`Missing ${name}.`);
    return value;
}

async function* prompt(sessionId, text) {
    yield { type: 'user', session_id: sessionId, parent_tool_use_id: null, message: { role: 'user', content: text } };
}

function permission(session, name, toolInput, context) {
    if (context.signal.aborted) return { behavior: 'deny', message: 'Request cancelled.' };
    return new Promise((resolve) => {
        const requestId = context.toolUseID;
        const finish = (result) => {
            context.signal.removeEventListener('abort', cancel);
            session.requests.delete(requestId);
            resolve(result);
        };
        const cancel = () => {
            finish({ behavior: 'deny', message: 'Request cancelled.' });
            session.event('request/cancelled', { requestId });
        };
        session.requests.set(requestId, { name, toolInput, finish });
        context.signal.addEventListener('abort', cancel, { once: true });
        session.event('request/pending', { requestId, name, input: toolInput });
    });
}

function connectionEnvironment(overrides) {
    if (!overrides) return undefined;
    const env = { ...process.env };
    for (const key of [
        'ANTHROPIC_BASE_URL', 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_CUSTOM_HEADERS',
        'CLAUDE_CODE_GATEWAY_HINT_HEADERS', 'CLAUDE_CODE_OAUTH_TOKEN'
    ]) {
        delete env[key];
        if (typeof overrides[key] === 'string') env[key] = overrides[key];
    }
    return env;
}

async function run(session, { cwd, text, resume, model, effort, connection }) {
    try {
        const stream = query({
            prompt: prompt(session.id, text),
            options: {
                cwd, model, effort, env: connectionEnvironment(connection), ...(resume ? { resume: session.id } : { sessionId: session.id }),
                pathToClaudeCodeExecutable: executable,
                abortController: session.abort,
                permissionMode: 'default',
                canUseTool: (name, value, context) => permission(session, name, value, context),
            },
        });
        for await (const message of stream) {
            if (message.session_id !== session.id) continue;
            // After a requested stop, the bridge's end event is authoritative.
            if (session.abort.signal.aborted && message.type === 'result') continue;
            session.event('turn/message', { message });
        }
        session.event('turn/ended', { interrupted: session.abort.signal.aborted });
    } catch (error) {
        session.event('turn/ended', { interrupted: session.abort.signal.aborted, error: error.message });
    } finally {
        for (const request of session.requests.values()) {
            request.finish({ behavior: 'deny', message: 'Session ended.' });
        }
        sessions.delete(session.id);
    }
}

function activeSession(params) {
    const session = sessions.get(params.sessionId);
    if (!session || session.turnId !== params.turnId) throw new Error('The original Claude Code turn is no longer active.');
    return session;
}

async function request(method, params) {
    switch (method) {
    case 'models/list': {
        const cwd = requireString(params.cwd, 'working directory');
        if (!isAbsolute(cwd)) throw new Error('Expected an absolute working directory.');
        const abortController = new AbortController();
        const timeout = setTimeout(() => abortController.abort(), 8000);
        async function* noPrompt() {}
        const stream = query({
            prompt: noPrompt(),
            options: { cwd, env: connectionEnvironment(params.connectionEnvironment), pathToClaudeCodeExecutable: executable, abortController, persistSession: false },
        });
        try { return await stream.supportedModels(); }
        finally { clearTimeout(timeout); stream.close(); }
    }
    case 'sessions/list':
        return (await listSessions(params.cwd ? { dir: params.cwd } : {}))
            .map(({ sessionId, summary, customTitle, lastModified, cwd }) => ({ sessionId, summary, customTitle, lastModified, cwd }));
    case 'sessions/read':
        return getSessionMessages(requireString(params.sessionId, 'session ID'), params.cwd ? { dir: params.cwd } : {});
    case 'turn/start': {
        const id = requireString(params.sessionId, 'session ID');
        const turnId = requireString(params.turnId, 'turn ID');
        const cwd = requireString(params.cwd, 'working directory');
        const text = requireString(params.text, 'prompt');
        if (!isAbsolute(cwd)) throw new Error('Expected an absolute working directory.');
        if (sessions.has(id)) throw new Error('This Claude Code session is already running.');
        const event = (event, data) => emit({ event, sessionId: id, turnId, ...data });
        const session = { id, turnId, event, requests: new Map(), abort: new AbortController() };
        sessions.set(id, session);
        void run(session, { cwd, text, resume: params.resume === true, model: params.model, effort: params.effort,
                            connection: params.connectionEnvironment });
        return {};
    }
    case 'turn/stop':
        activeSession(params).abort.abort();
        return {};
    case 'request/reply': {
        const session = activeSession(params);
        const pending = session.requests.get(params.requestId);
        if (!pending) throw new Error('The original Claude Code request is no longer pending.');
        if (params.decision === 'deny') {
            pending.finish({ behavior: 'deny', message: 'Declined in CodeShepherd.' });
        } else if (params.decision === 'allow') {
            if (pending.name === 'AskUserQuestion') {
                const questions = pending.toolInput.questions;
                const answers = params.answers;
                const nonempty = (value) => typeof value === 'string' && value.trim().length > 0;
                if (!Array.isArray(questions) || !answers || questions.some(({ question, multiSelect }) => {
                    if (!Object.hasOwn(answers, question)) return true;
                    const answer = answers[question];
                    if (multiSelect && Array.isArray(answer)) return answer.length === 0 || !answer.every(nonempty);
                    return !nonempty(answer);
                })) {
                    throw new Error('Answer each of the original questions.');
                }
                pending.finish({ behavior: 'allow', updatedInput: { ...pending.toolInput, answers } });
            } else {
                pending.finish({ behavior: 'allow', updatedInput: pending.toolInput });
            }
        } else {
            throw new Error('Expected an allow or deny decision.');
        }
        return {};
    }
    default: throw new Error('Unknown Claude Code bridge method.');
    }
}

input.on('line', async (line) => {
    let command;
    try {
        command = JSON.parse(line);
        const result = await request(command.method, command.params ?? {});
        emit({ id: command.id, result });
    } catch (error) {
        emit({ id: command?.id ?? null, error: error.message });
    }
});
input.on('close', () => {
    for (const session of sessions.values()) session.abort.abort();
});
