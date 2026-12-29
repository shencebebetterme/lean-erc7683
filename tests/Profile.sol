// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.35;

// Local fixtures installed at the synthetic addresses in Intents.Order.
// Setup, minting and cross-chain attestations are controlled by the harness.
address constant ESCROW = 0x1111111111111111111111111111111111111111;
address constant PAY = 0x2222222222222222222222222222222222222222;
address constant GATEWAY = 0x3333333333333333333333333333333333333333;
address constant OUT = 0x4444444444444444444444444444444444444444;

struct Order {
    uint256 id;
    address maker;
    address beneficiary;
    uint256 units;
    uint256 minimum;
    uint256 cap;
    uint256 fromTime;
    uint256 untilTime;
}

error Unavailable();

contract Resolver {
    struct Assumption { string name; bytes data; }
    struct ResolvedOrder {
        bytes[] steps;
        bytes[] variables;
        bytes[] payments;
        Assumption[] assumptions;
    }

    function ia(uint8 chain, address account) private pure returns (bytes memory) {
        return abi.encodePacked(hex"0001000001", chain, hex"14", account);
    }

    function constantValue(uint256 n) private pure returns (bytes memory) {
        return abi.encodeWithSignature("Constant(uint256)", n);
    }

    function resolve(bytes calldata payload) external view returns (ResolvedOrder memory r) {
        require(block.chainid == 1);
        Order memory o = abi.decode(payload, (Order));
        require(o.id != 0 && o.maker != address(0) && o.maker != ESCROW);
        require(o.beneficiary != address(0) && o.beneficiary != GATEWAY && o.units > 0);
        require(o.minimum > 0 && o.minimum <= o.cap && o.fromTime <= o.untilTime);

        bytes[] memory args = new bytes[](4);
        args[0] = abi.encode("", o.id);
        args[1] = abi.encode("", o.beneficiary);
        args[2] = abi.encode("", o.units);
        args[3] = abi.encode(uint256(0));
        bytes[] memory attrs = new bytes[](3);
        attrs[0] = abi.encodeWithSignature("SpendsERC20(bytes,bytes,bytes,bytes)",
            ia(10, OUT), constantValue(o.units), ia(10, GATEWAY), ia(10, o.beneficiary));
        attrs[1] = abi.encodeWithSignature("TimingBounds(string,bytes,bytes)",
            "block.timestamp", constantValue(o.fromTime), constantValue(o.untilTime));
        attrs[2] = abi.encodeWithSignature("RevertPolicy(string,bytes)",
            "abort", abi.encodePacked(Unavailable.selector));

        r.steps = new bytes[](1);
        r.steps[0] = abi.encodeWithSignature("Call(bytes,bytes4,bytes[],bytes[])",
            ia(10, GATEWAY), Gateway.deliver.selector, args, attrs);
        r.variables = new bytes[](1);
        r.variables[0] = abi.encodeWithSignature("PaymentRecipient()");
        r.payments = new bytes[](1);
        r.payments[0] = abi.encodeWithSignature("ERC20(bytes,bytes,bytes,uint256,uint256,uint256)",
            ia(1, PAY), ia(1, ESCROW), constantValue(o.minimum), 0, 0, 60);
        r.assumptions = new Assumption[](2);
        r.assumptions[0] = Assumption("FrozenEscrowV1", payload);
        r.assumptions[1] = Assumption("DestinationFinalityV1", abi.encode(uint256(10), GATEWAY, OUT, o.id));
    }
}

// Exact-transfer token subset for measuring real balance and allowance changes.
contract Token {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    event Transfer(address indexed from, address indexed to, uint256 amount);

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        return move(from, to, amount);
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return move(msg.sender, to, amount);
    }

    function move(address from, address to, uint256 amount) private returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
        return true;
    }
}

contract Gateway {
    Order private order;
    bool private unavailable;
    address public chosen;

    function setup(Order calldata o, bool fail) external {
        require(order.id == 0 && block.chainid == 10);
        order = o;
        unavailable = fail;
    }

    function deliver(uint256 id, address to, uint256 amount, address recipient) external {
        require(chosen == address(0) && recipient != address(0) && recipient != ESCROW);
        require(id == order.id && to == order.beneficiary && amount == order.units);
        require(block.timestamp >= order.fromTime && block.timestamp <= order.untilTime);
        require(msg.sender != to);
        if (unavailable) revert Unavailable();
        chosen = recipient;
        require(Token(OUT).transferFrom(msg.sender, to, amount));
    }
}

contract Escrow {
    enum Phase { Empty, Funded, Due, Refundable, Closed }
    Phase public phase;
    Order private order;
    address private recipient;

    function setup(Order calldata o) external {
        require(phase == Phase.Empty && block.chainid == 1);
        require(Token(PAY).balanceOf(address(this)) == o.cap);
        order = o;
        phase = Phase.Funded;
    }

    // Models the trusted finality feed. Zero denotes a final no-delivery result.
    function attest(address recorded) external {
        require(phase == Phase.Funded);
        recipient = recorded;
        phase = recorded == address(0) ? Phase.Refundable : Phase.Due;
    }

    function pay(uint256 id, address to, uint256 amount) external {
        require(phase == Phase.Due && id == order.id && to == recipient);
        require(amount >= order.minimum && amount <= order.cap);
        phase = amount == order.cap ? Phase.Closed : Phase.Refundable;
        require(Token(PAY).transfer(to, amount));
    }

    function refund(uint256 id, address to, uint256 amount) external {
        require(phase == Phase.Refundable && id == order.id && to == order.maker);
        require(amount > 0 && amount == Token(PAY).balanceOf(address(this)));
        phase = Phase.Closed;
        require(Token(PAY).transfer(to, amount));
    }
}
