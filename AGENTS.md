# Stebe

Stebe is a programming language and compiler for building exceptional native user interfaces with coding agents, paired with a spatial visualisation product built downstream of it.

The system is structured like an onion with a strict one-way dependency:

1. **Stebe the language** makes entire classes of agent mistakes impossible to express or impossible to compile. It stands alone and delivers full value even with no viewer installed.
2. **Stebe the visualisation product** exploits what the compiler already knows to give humans and agents complete visibility and control over the whole application. It never rediscovers or duplicates anything the language already knows.

---

## Part 1: Stebe the language

The fundamental idea is that many mistakes agents make when building software should be impossible to express in the first place. Others should prevent compilation. Every mistake we eliminate this way is one that nobody ever has to discover, explain or fix again.

We want developers to spend their attention on what the product should be, how it should feel and whether it solves their problem.

### Shift left

This is the central engineering principle of Stebe.

Whenever an agent makes a mistake, ask what allowed it to make that mistake. Identify the general class of failure and work backwards until you find the earliest point at which it could have been prevented.

In decreasing order of preference:

1. Eliminate the decision entirely.
2. Design the language so that incorrect programmes cannot be expressed.
3. Reject incorrect programmes during compilation.
4. Derive and verify the relevant behaviour automatically.
5. Give the agent enough precise information to correct its own work.
6. Involve the human where genuine product judgement is required.

Before writing a UI test, integration test, linter, prompt, instruction or piece of documentation, stop and ask why the guarantee you want is not already a property of the language.

Apply the same reasoning to Stebe itself. If two parts of the compiler can disagree about the application, ask why they have independent representations of the same fact. If an agent can forget a necessary step, ask why that step exists.

### Design for agents

Agents are the primary authors of Stebe programmes. Design the language around their strengths and weaknesses.

- Make correct programmes straightforward to write, read and change.
- Make relationships explicit and consequences discoverable. Minimise the amount of context an agent needs to make a local change safely.
- Give every concept one obvious expression. Prefer a small number of orthogonal primitives that compose naturally over a growing catalogue of special cases.
- Put deterministic knowledge and enforcement in software. Leave intelligence, creativity and judgement to the models and the people using them.

### Preserve expressiveness

Making bad interfaces impossible is worthless if it also makes great interfaces impossible.

The best applications have distinctive identities. They exploit the capabilities of their platform and sometimes deliberately depart from convention. Understand why a convention exists before deciding which part of it deserves mechanical enforcement.

Make the excellent implementation the easiest one to write.

---

## Part 2: Stebe the visualisation product

The compiler that builds your application also builds its design environment.

Every time you compile your application, you get a complete, deterministic visual and structural representation of it for free. There is nothing to configure, maintain, synchronise or remember to ask your agent to produce.

This is a fundamental consequence of the language design. Because the compiler understands the application, it can expose everything it knows about it.

### See the whole application

Imagine describing a new feature to an agent and watching it take shape in front of you.

Every screen, state, interaction and transition is visible. You can explore the entire application at once, follow individual user journeys, inspect the components from which they are composed and see how the experience changes across devices and circumstances.

What you see is derived directly from the implementation, using the same design system, native rendering and coherent application state.

### Give agents the same visibility

The compiler produces representations optimised for both humans and agents.

An agent should be able to understand the structure and behaviour of an entire application without reconstructing it from thousands of lines of source code.

When an agent changes something, it should automatically understand the consequences throughout the application. Everything the compiler knows that could help the agent make a better decision should be available to it at the moment it needs it.

### Design through iteration

The design environment should make it natural to explore alternatives, compare entire journeys before and after a change, edit copy directly and leave feedback on precisely what you mean.

Preserve the relationship between each iteration, the original human intent, the feedback that informed it and the resulting implementation. Both humans and agents should be able to recover that context at any point in the application's history.

### Derive once, use everywhere

The same compiled representation should enable design review, interactive exploration, automated demonstrations, user journey replay, screenshots and other downstream applications.

Every new use of this information should become cheaper because the compiler already understands it.

The visualisation product is one consumer of the compiler's knowledge. It should never need to rediscover what the compiler already knows.

---

## Judge the result

Work backwards from the experience of someone building and using a real application. Verify the actual outcome, never a proxy. Be precise about what the compiler establishes, what execution demonstrates and what still requires human judgement.

A successful improvement makes an entire class of future applications better, with less effort from their developers.
