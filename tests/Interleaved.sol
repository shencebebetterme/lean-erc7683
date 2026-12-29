// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.35;

import {Order, Token, PAY, OUT} from "./Profile.sol";

// Local fixtures only. The harness admits orders and supplies the attestations.
// The two source EVMs have separate state, even at the same contract address.
contract BatchPool {
    struct Deposit { uint256 minimum; uint256 balance; address maker; bool paid; }
    mapping(uint256 => Deposit) private deposits;
    mapping(uint256 => mapping(uint256 => mapping(uint256 => bool))) private claimed;
    uint256 public reserved;
    event Paid(uint256 indexed id, uint256 chainId, uint256 receipt, uint256 logIndex);
    event Refunded(uint256 indexed id);

    function open(Order calldata o) external {
        require(block.chainid != 10 && o.maker != address(0) && deposits[o.id].maker == address(0));
        require(o.id != 0 && o.minimum > 0 && o.minimum <= o.cap);
        reserved += o.cap;
        require(Token(PAY).balanceOf(address(this)) == reserved);
        deposits[o.id] = Deposit(o.minimum, o.cap, o.maker, false);
    }

    // Trusted relay input for this fixture. The local consumed-receipt map
    // cannot establish that a delivery was made for this source domain.
    function pay(uint256 id, address to, uint256 amount, uint256 chainId,
                 uint256 receipt, uint256 logIndex) external {
        Deposit storage d = deposits[id];
        require(d.maker != address(0) && !d.paid && to != address(0));
        require(d.minimum <= amount && amount <= d.balance);
        require(chainId == 10 && receipt > 0 && logIndex == 1);
        require(!claimed[chainId][receipt][logIndex]);
        claimed[chainId][receipt][logIndex] = true;
        d.paid = true;
        d.balance -= amount;
        reserved -= amount;
        require(Token(PAY).transfer(to, amount));
        emit Paid(id, chainId, receipt, logIndex);
    }

    function refund(uint256 id) external {
        Deposit storage d = deposits[id];
        require(d.paid && d.balance > 0);
        uint256 n = d.balance;
        d.balance = 0;
        reserved -= n;
        require(Token(PAY).transfer(d.maker, n));
        emit Refunded(id);
    }
}

contract BatchGateway {
    mapping(uint256 => mapping(address => mapping(uint256 => Order))) private orders;
    event Delivered(uint256 indexed chainId, address indexed pool, uint256 indexed id);

    function configure(uint256 source, address pool, Order calldata o) external {
        require(block.chainid == 10 && o.id != 0);
        require(orders[source][pool][o.id].id == 0);
        orders[source][pool][o.id] = o;
    }

    function deliver(uint256 source, address pool, uint256 id, address to, uint256 amount,
                     address recipient) external {
        Order storage o = orders[source][pool][id];
        require(o.id != 0 && o.beneficiary == to && o.units == amount && amount > 0);
        require(recipient != address(0) && block.timestamp >= o.fromTime && block.timestamp <= o.untilTime);
        delete orders[source][pool][id];
        require(Token(OUT).transferFrom(msg.sender, to, amount));
        emit Delivered(source, pool, id);
    }
}
