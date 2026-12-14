import { createInterface } from 'node:readline';
import { execFile } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { isAbsolute, join } from 'node:path';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { promisify } from 'node:util';
import { getSessionMessages, listSessions, query } from '@anthropic-ai/claude-agent-sdk';

const executable = process.argv[2];
if (!executable || !isAbsolute(executable)) throw new Error('Expected the absolute path to Claude Code.');

const sessions = new Map();
const lastForegroundCost = new Map();
const input = createInterface({ input: process.stdin, crlfDelay: Infinity });
const emit = (value) => process.stdout.write(`${JSON.stringify(value)}\n`);
const runCLI = promisify(execFile);

async function terminalSessionStatuses() {
    try {
        const { stdout } = await runCLI(executable, ['agents', '--json'], { timeout: 5000 });
        return new Map(JSON.parse(stdout)
            .filter(({ kind, sessionId }) => kind === 'interactive' && typeof sessionId === 'string')
            .map(({ sessionId, status }) => [sessionId.toLowerCase(), status ?? 'open']));
    } catch {
        // Older CLIs can still supply saved transcripts without a live session listing.
        return new Map();
    }
}

function requireString(value, name) {
    if (typeof value !== 'string' || !value.trim()) throw new Error(`Missing ${name}.`);
    return value;
}

function conversationInput(sessionId) {
    const pending = [];
    let wake;
    let closed = false;
    return {
        get closed() { return closed; },
        send(messageId, text, accepted) {
            const message = { type: 'user', uuid: messageId, session_id: sessionId, parent_tool_use_id: null,
                              message: { role: 'user', content: text } };
            if (accepted) message.priority = 'now';
            pending.push({ message, accepted });
            wake?.();
        },
        close() {
            closed = true;
            for (const entry of pending.splice(0)) entry.accepted?.(false);
            wake?.();
        },
        async *messages() {
            while (!closed) {
                if (!pending.length) await new Promise(resolve => { wake = resolve; });
                wake = undefined;
                if (closed) break;
                const entry = pending.shift();
                if (!entry) continue;
                entry.accepted?.(true);
                yield entry.message;
            }
        }
    };
}

function permission(session, name, toolInput, context) {
    const turn = session.active;
    if (context.signal.aborted || !turn) return { behavior: 'deny', message: 'No foreground turn is active.' };
    return new Promise((resolve) => {
        const requestId = context.toolUseID;
        const finish = (result) => {
            context.signal.removeEventListener('abort', cancel);
            session.requests.delete(requestId);
            resolve(result);
        };
        const cancel = () => {
            finish({ behavior: 'deny', message: 'Request cancelled.' });
            turn.event('request/cancelled', { requestId });
        };
        session.requests.set(requestId, { name, toolInput, finish });
        context.signal.addEventListener('abort', cancel, { once: true });
        turn.event('request/pending', { requestId, name, input: toolInput });
    });
}

const gatewayKeys = [
    'ANTHROPIC_BASE_URL', 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_CUSTOM_HEADERS',
    'CLAUDE_CODE_GATEWAY_HINT_HEADERS'
];
const alternateProviderKeys = [
    'CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY',
    'CLAUDE_CODE_USE_ANTHROPIC_AWS', 'CLAUDE_CODE_USE_ANTHROPIC_GCP'
];

function runtimeQueryOptions(overrides) {
    if (!overrides) return {};
    const gateway = typeof overrides.ANTHROPIC_BASE_URL === 'string';
    const route = Object.fromEntries([...gatewayKeys, ...alternateProviderKeys].map(key => [key, '']));
    route.ANTHROPIC_BASE_URL = 'https://api.anthropic.com';
    for (const key of gatewayKeys) {
        if (typeof overrides[key] === 'string') route[key] = overrides[key];
    }
    if (gateway) {
        route.CLAUDE_CODE_OAUTH_TOKEN = '';
        route.ANTHROPIC_MODEL = '';
    }
    const env = { ...process.env, ...route };
    if (gateway) {
        for (const key of Object.keys(env)) {
            if (key.startsWith('ANTHROPIC_DEFAULT_') || key.startsWith('ANTHROPIC_CUSTOM_MODEL_OPTION')) delete env[key];
        }
    }

    // Claude Code can apply a project's env after the process starts. Override
    // the routing keys at the flag-settings layer and leave tool settings loaded.
    // Use a private file so credentials never appear in process arguments.
    const directory = mkdtempSync(join(tmpdir(), 'codeshepherd-claude-'));
    const settings = join(directory, 'settings.json');
    const cleanup = () => rmSync(directory, { recursive: true, force: true });
    try {
        writeFileSync(settings, JSON.stringify({ env: route }), { mode: 0o600, flag: 'wx' });
        return { env, settings, cleanup };
    } catch (error) {
        cleanup();
        throw error;
    }
}

// A side question needs the live Query. Never feed it to the user-message iterator.
function releaseSide(session) {
    const side = session.side;
    if (!side) return;
    session.side = undefined;
    clearTimeout(side.expiry);
    side.abort.abort();
    if (!session.active && !session.background.size) session.input.close();
}

async function run(session, { cwd, resume, model, effort, connection }) {
    let cleanup;
    let stream;
    let terminalResult;
    let failure;
    try {
        const runtime = runtimeQueryOptions(connection);
        cleanup = runtime.cleanup;
        stream = query({
            prompt: session.input.messages(),
            options: {
                cwd, model, effort, env: runtime.env, settings: runtime.settings, ...(resume ? { resume: session.id } : { sessionId: session.id }),
                pathToClaudeCodeExecutable: executable,
                abortController: session.abort,
                permissionMode: 'default',
                canUseTool: (name, value, context) => permission(session, name, value, context),
            },
        });
        for await (const message of stream) {
            if (message.session_id !== session.id) continue;
            const turn = session.active;
            if (message.type === 'result') {
                if (!turn || session.abort.signal.aborted || message.parent_tool_use_id || message.agent_id) continue;
                const ids = message.user_message_uuids ?? (message.user_message_uuid ? [message.user_message_uuid] : []);
                const remaining = turn.awaitingResult.size;
                for (const id of ids) turn.awaitingResult.delete(id);
                if (ids.length && turn.awaitingResult.size === remaining) continue;
                // A follow-up sent just as Claude finished can get its own result.
                if (ids.length && turn.awaitingResult.size && !message.is_error) continue;
                const cost = message.total_cost_usd;
                const baseline = lastForegroundCost.get(session.id);
                if (!message.is_error && !session.background.size && Number.isFinite(cost) && cost >= 0) {
                    if (baseline !== undefined && cost >= baseline) {
                        message.codeshepherd_turn_cost_usd = cost - baseline;
                    }
                    lastForegroundCost.set(session.id, cost);
                } else {
                    lastForegroundCost.delete(session.id);
                }
                if (turn.sideQuestions && !message.is_error && message.subtype === 'success') {
                    const expiry = setTimeout(() => releaseSide(session), 15000);
                    session.side = { turn, stream, expiry, abort: new AbortController() };
                }
                if (session.background.size || session.side) {
                    session.active = undefined;
                    session.lastTurn = turn;
                    turn.event('turn/message', { message });
                } else {
                    terminalResult = message;
                    session.input.close();
                }
                continue;
            }
            const taskId = message.type === 'system' ? message.task_id : undefined;
            if (message.type === 'system' && message.subtype === 'background_tasks_changed') {
                session.background = new Set(message.tasks.filter(task => !task.ambient).map(task => task.task_id));
            }
            if (taskId && message.subtype === 'task_started' && turn) {
                session.taskTurns.set(taskId, turn);
                if (message.is_backgrounded && !message.ambient) session.background.add(taskId);
            }
            const owner = session.taskTurns.get(taskId) ?? turn ?? session.lastTurn;
            owner?.event('turn/message', { message });
            if (taskId && message.subtype === 'task_notification') {
                session.background.delete(taskId);
                session.taskTurns.delete(taskId);
            }
            if (!session.active && !session.background.size && !session.side) session.input.close();
        }
    } catch (error) {
        failure = error.message;
    } finally {
        releaseSide(session);
        session.input.close();
        try { stream?.close(); }
        catch (error) { failure ??= error.message; }
        try { cleanup?.(); }
        catch (error) { failure ??= error.message; }
        for (const request of session.requests.values()) {
            request.finish({ behavior: 'deny', message: 'Session ended.' });
        }
        sessions.delete(session.id);
        if (terminalResult) session.active?.event('turn/message', { message: terminalResult });
        for (const turn of new Set([session.active, session.lastTurn, ...session.taskTurns.values()])) {
            turn?.event('turn/ended', { interrupted: session.abort.signal.aborted, error: failure });
        }
    }
}

function activeSession(params) {
    const session = sessions.get(params.sessionId);
    if (!session || session.active?.id !== params.turnId) throw new Error('The original Claude Code turn is no longer active.');
    return session;
}

async function request(method, params) {
    switch (method) {
    case 'turn/releaseSide':
    case 'turn/sideQuestion': {
        const session = sessions.get(params.sessionId);
        const side = session?.side;
        if (!side || side.turn.id !== params.turnId || session.active) {
            throw new Error('Claude Code side question is no longer available.');
        }
        if (method === 'turn/releaseSide') {
            releaseSide(session);
            return {};
        }
        if (side.started) throw new Error('A delivery check already started for this turn.');
        side.started = true;
        clearTimeout(side.expiry);
        side.expiry = setTimeout(() => releaseSide(session), 120000);
        try {
            const answer = await side.stream.askSideQuestion(requireString(params.question, 'question'),
                                                             { signal: side.abort.signal });
            if (session.side !== side || !answer || answer.synthetic || answer.refusalFallback) {
                throw new Error('Claude Code did not confirm the side answer.');
            }
            return { answer: requireString(answer.response, 'side answer') };
        } finally {
            if (session.side === side) releaseSide(session);
        }
    }
    case 'evaluation/run': {
        const model = requireString(params.model, 'model');
        const instructions = requireString(params.instructions, 'instructions');
        const context = requireString(params.context, 'context');
        if (!params.schema || typeof params.schema !== 'object') throw new Error('Missing JSON schema.');
        const runtime = runtimeQueryOptions(params.connectionEnvironment);
        const cwd = mkdtempSync(join(tmpdir(), 'codeshepherd-evaluation-'));
        const abortController = new AbortController();
        const timeoutMS = 120000;
        let timedOut = false;
        const deadline = setTimeout(() => {
            timedOut = true;
            abortController.abort();
        }, timeoutMS);
        let stream;
        try {
            async function* attachedPrompt() {
                yield { type: 'user', session_id: '', parent_tool_use_id: null,
                        message: { role: 'user', content: params.content } };
            }
            stream = query({
                prompt: Array.isArray(params.content) ? attachedPrompt() : context,
                options: {
                    cwd, model, env: { ...(runtime.env ?? process.env), ENABLE_TOOL_SEARCH: 'false' },
                    settings: runtime.settings, systemPrompt: instructions,
                    pathToClaudeCodeExecutable: executable, abortController, persistSession: false,
                    tools: [], mcpServers: {}, strictMcpConfig: true, settingSources: [],
                    permissionMode: 'dontAsk', canUseTool: async () => ({ behavior: 'deny', message: 'Evaluation is read-only.' }),
                    outputFormat: { type: 'json_schema', schema: params.schema }
                }
            });
            let served;
            for await (const message of stream) {
                if (message.type === 'assistant') {
                    served = message.message?.model ?? served;
                    const items = message.message?.content ?? [];
                    if (items.some(item => item.type === 'tool_use' && item.name !== 'StructuredOutput')) {
                        abortController.abort();
                        throw new Error('Claude Code exposed an execution tool during evaluation.');
                    }
                }
                if (message.type !== 'result') continue;
                if (message.is_error || message.subtype !== 'success') {
                    const status = Number.isInteger(message.api_error_status) ? ` (HTTP ${message.api_error_status})` : '';
                    throw new Error(`Claude Code evaluation ended with ${message.subtype ?? 'an error'}${status}.`);
                }
                if (message.structured_output == null) {
                    const reason = message.stop_reason ? ` Stop reason: ${message.stop_reason}.` : '';
                    throw new Error(`Claude Code finished without validated structured output.${reason}`);
                }
                if (!served) throw new Error('Claude Code did not identify the model that served the evaluation.');
                return { id: message.uuid, model: served, output: JSON.stringify(message.structured_output),
                         inputTokens: message.usage?.input_tokens, outputTokens: message.usage?.output_tokens,
                         costUSD: message.total_cost_usd };
            }
            throw new Error('Claude Code ended before returning an evaluation.');
        } catch (error) {
            if (timedOut) throw new Error(`Claude Code evaluation timed out after ${timeoutMS / 1000} s.`);
            throw error;
        } finally {
            clearTimeout(deadline);
            try { stream?.close(); }
            finally {
                runtime.cleanup?.();
                rmSync(cwd, { recursive: true, force: true });
            }
        }
    }

    case 'models/list': {
        const cwd = requireString(params.cwd, 'working directory');
        if (!isAbsolute(cwd)) throw new Error('Expected an absolute working directory.');
        const abortController = new AbortController();
        const timeout = setTimeout(() => abortController.abort(), 8000);
        async function* noPrompt() {}
        let cleanup;
        let stream;
        try {
            const runtime = runtimeQueryOptions(params.connectionEnvironment);
            cleanup = runtime.cleanup;
            stream = query({
                prompt: noPrompt(),
                options: { cwd, env: runtime.env, settings: runtime.settings, pathToClaudeCodeExecutable: executable,
                           abortController, persistSession: false },
            });
            return await stream.supportedModels();
        } finally {
            clearTimeout(timeout);
            stream?.close();
            cleanup?.();
        }
    }
    case 'sessions/list': {
        const [saved, terminalStatuses] = await Promise.all([
            listSessions(params.cwd ? { dir: params.cwd } : {}), terminalSessionStatuses()
        ]);
        return saved.map(({ sessionId, summary, customTitle, createdAt, lastModified, cwd }) => ({
            sessionId, summary, customTitle, createdAt, lastModified, cwd,
            terminalStatus: terminalStatuses.get(sessionId.toLowerCase())
        }));
    }
    case 'sessions/read':
        return getSessionMessages(requireString(params.sessionId, 'session ID'), params.cwd ? { dir: params.cwd } : {});
    case 'turn/start': {
        const id = requireString(params.sessionId, 'session ID');
        const turnId = requireString(params.turnId, 'turn ID');
        const cwd = requireString(params.cwd, 'working directory');
        const text = requireString(params.text, 'prompt');
        if (!isAbsolute(cwd)) throw new Error('Expected an absolute working directory.');
        const event = (event, data) => emit({ event, sessionId: id, turnId, ...data });
        const messageId = params.messageId === undefined ? randomUUID() : requireString(params.messageId, 'message ID');
        const turn = { id: turnId, awaitingResult: new Set([messageId]), event,
                       sideQuestions: params.sideQuestions === true };
        function sendOpeningMessage(session) {
            if (params.confirmInputHandoff === true) {
                return new Promise(resolve => session.input.send(messageId, text,
                    accepted => resolve({ status: accepted ? 'accepted' : 'turnEnded' })));
            }
            session.input.send(messageId, text);
            return {};
        }
        const existing = sessions.get(id);
        if (existing) {
            if (existing.active || !params.resume || existing.cwd !== cwd) {
                throw new Error('This Claude Code session is already running.');
            }
            releaseSide(existing);
            if (existing.input.closed) {
                await existing.finished;
                return request(method, params);
            }
            existing.active = turn;
            return sendOpeningMessage(existing);
        }
        const session = { id, cwd, active: turn, input: conversationInput(id), requests: new Map(),
                          background: new Set(), taskTurns: new Map(), abort: new AbortController() };
        if (!params.resume) lastForegroundCost.set(id, 0);
        const response = sendOpeningMessage(session);
        sessions.set(id, session);
        session.finished = run(session, { cwd, resume: params.resume === true, model: params.model, effort: params.effort,
                                          connection: params.connectionEnvironment });
        return response;
    }
    case 'turn/steer': {
        const session = sessions.get(params.sessionId);
        if (!session || session.active?.id !== params.turnId) {
            return { status: 'turnEnded' };
        }
        if (session.input.closed || session.abort.signal.aborted) {
            // Publish the turn's terminal event before the caller tries to resume.
            await session.finished;
            return { status: 'turnEnded' };
        }
        const messageId = requireString(params.messageId, 'message ID');
        const text = requireString(params.text, 'prompt');
        session.active.awaitingResult.add(messageId);
        const accepted = await new Promise(resolve => session.input.send(messageId, text, resolve));
        if (accepted) return {};
        await session.finished;
        return { status: 'turnEnded' };
    }
    case 'turn/stop':
        const session = activeSession(params);
        session.input.close();
        session.abort.abort();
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
    for (const session of sessions.values()) {
        releaseSide(session);
        session.input.close();
        session.abort.abort();
    }
});
